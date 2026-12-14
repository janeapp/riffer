# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Tools::Runtime
  # @rbs @runner: Riffer::Runner

  #--
  #: (runner: Riffer::Runner) -> void
  def initialize(runner:)
    if instance_of?(Riffer::Tools::Runtime)
      raise NotImplementedError,
            "#{self.class} is abstract — use a subclass like Riffer::Tools::Runtime::Inline"
    end

    @runner = runner
  end

  # +on_event+ receives a ToolExecutionStart and a ToolExecutionDone per call, always on the caller's thread and fiber.
  #--
  #: (Array[Riffer::Messages::Assistant::ToolCall], tools: Array[singleton(Riffer::Tool)], context: Riffer::Agent::Context?, ?assistant_message: Riffer::Messages::Assistant?, ?tags: Hash[String, String], ?on_event: (^(Riffer::StreamEvents::Base) -> void)?) -> Array[[Riffer::Messages::Assistant::ToolCall, Riffer::Tools::Response]]
  def execute(tool_calls, tools:, context:, assistant_message: nil, tags: {}, on_event: nil)
    # Each Runner worker runs in its own thread/fiber, where the OTEL context
    # starts empty — capture here so the execute_tool span parents correctly.
    trace_context = Riffer::Tracing.current_context
    relay_events(on_event) do |emit|
      @runner.map(tool_calls, context: context) do |tool_call|
        Riffer::Tracing.with_context(trace_context) do
          announce_tool_call(tool_call, emit) do
            # Outside around_tool_call so host enrichment spans nest beneath it.
            instrument_tool_call(tool_call, tags) do
              around_tool_call(tool_call, context: context, assistant_message: assistant_message) do
                dispatch_tool_call(tool_call, tools: tools, context: context, assistant_message: assistant_message)
              end
            end
          end
        end
      end
    end
  end

  # Overrides must +yield+ and return its Response.
  #--
  #: (Riffer::Messages::Assistant::ToolCall, context: Riffer::Agent::Context?, ?assistant_message: Riffer::Messages::Assistant?) { () -> Riffer::Tools::Response } -> Riffer::Tools::Response
  def around_tool_call(_tool_call, context:, assistant_message: nil)
    yield
  end

  private

  # A stream's yielder only accepts writes from the stream's own fiber, which a concurrent runner keeps busy until the
  # whole batch ends. So the batch runs on a relay thread while this fiber hands each event on as it arrives.
  #--
  #: [T] ((^(Riffer::StreamEvents::Base) -> void)?) { ((^(Riffer::StreamEvents::Base) -> void)?) -> T } -> T
  def relay_events(on_event)
    return yield(on_event) if on_event.nil? || @runner.is_a?(Riffer::Runner::Sequential)

    events = Thread::Queue.new
    batch = Thread.new do
      Thread.current.report_on_exception = false
      yield ->(event) { events << event }
    ensure
      events.close
    end
    begin
      while (event = events.pop)
        on_event.call(event)
      end
      batch.value
    ensure
      # A consumer that leaves the stream early still waits for the calls in flight, so none keeps running unseen.
      settle(batch)
    end
  end

  #--
  #: (Thread) -> void
  def settle(thread)
    thread.join
  rescue StandardError
    # Either +value+ has already raised it, or the stream was left and nothing is waiting for the result.
  end

  #--
  #: (Riffer::Messages::Assistant::ToolCall, (^(Riffer::StreamEvents::Base) -> void)?) { () -> [Riffer::Messages::Assistant::ToolCall, Riffer::Tools::Response] } -> [Riffer::Messages::Assistant::ToolCall, Riffer::Tools::Response]
  def announce_tool_call(tool_call, on_event)
    return yield unless on_event

    call_id = tool_call.call_id
    name = tool_call.name
    arguments = tool_call.arguments
    on_event.call(Riffer::StreamEvents::ToolExecutionStart.new(call_id: call_id, name: name, arguments: arguments))
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    outcome = yield
    response = outcome[1]
    on_event.call(
      Riffer::StreamEvents::ToolExecutionDone.new(
        call_id: call_id,
        name: name,
        arguments: arguments,
        content: response.content,
        error: response.error_message,
        error_type: response.error_type,
        duration: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at,
      ),
    )
    outcome
  end

  #--
  #: (Riffer::Messages::Assistant::ToolCall, ?Hash[String, String]) { () -> Riffer::Tools::Response } -> [Riffer::Messages::Assistant::ToolCall, Riffer::Tools::Response]
  def instrument_tool_call(tool_call, tags = {})
    result = in_tool_span(tool_call, tags) do |span|
      response = yield
      record_tool_outcome(span, response)
      response
    end
    [tool_call, result] #: [Riffer::Messages::Assistant::ToolCall, Riffer::Tools::Response]
  end

  # Subclasses override this to dispatch elsewhere (e.g. HTTP, gRPC).
  #--
  #: (Riffer::Messages::Assistant::ToolCall, tools: Array[singleton(Riffer::Tool)], context: Riffer::Agent::Context?, ?assistant_message: Riffer::Messages::Assistant?) -> Riffer::Tools::Response
  def dispatch_tool_call(tool_call, tools:, context:, assistant_message: nil)
    tool_class = tools.find { |tc| tc.name == tool_call.name }

    if tool_class.nil? && context&.deferred_tools&.any? { |tool| tool.name == tool_call.name }
      return Riffer::Tools::Response.error("Tool '#{tool_call.name}' has not been loaded", type: :tool_not_loaded)
    end

    if tool_class.nil?
      return Riffer::Tools::Response.error(
        "Unknown tool '#{tool_call.name}'",
        type: :unknown_tool,
      )
    end

    tool_instance = tool_class.new
    arguments = parse_arguments(tool_call.arguments)

    unless arguments.is_a?(Hash)
      return invalid_arguments_error(
        "Invalid tool arguments: expected an object, got #{arguments.class}",
        tool_call.arguments,
      )
    end

    tool_instance.call_with_validation(context: context, **arguments)
  rescue JSON::ParserError => e
    invalid_arguments_error("Invalid JSON in tool arguments: #{e.message}", tool_call.arguments)
  end

  #--
  #: (String, String) -> Riffer::Tools::Response
  def invalid_arguments_error(message, arguments)
    Riffer::Tools::Response.error("#{message}. Received: #{arguments}", type: :validation_error)
  end

  #--
  #: (String) -> untyped
  def parse_arguments(arguments)
    return {} if arguments.empty?

    JSON.parse(arguments, symbolize_names: true)
  end

  #--
  #: [R] (Riffer::Messages::Assistant::ToolCall, ?Hash[String, String]) { ((Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span)) -> R } -> R
  def in_tool_span(tool_call, tags = {})
    Riffer::Tracing.in_span(
      "execute_tool #{tool_call.name}",
      attributes: tool_span_attributes(tool_call, tags),
      kind: :internal,
    ) do |span|
      capture_tool_arguments(span, tool_call)
      yield span
    rescue StandardError => e
      # The backend records the exception and error status on the re-raise;
      # error.type is the one semconv attribute it doesn't set.
      span.set_attribute("error.type", e.class.name)
      raise
    end
  end

  #--
  #: (Riffer::Messages::Assistant::ToolCall, ?Hash[String, String]) -> Hash[String, untyped]
  def tool_span_attributes(tool_call, tags = {})
    {
      "gen_ai.operation.name" => "execute_tool",
      "gen_ai.tool.name" => tool_call.name,
      "gen_ai.tool.call.id" => tool_call.call_id,
    }.merge(tag_attributes(tags))
  end

  #--
  #: (Hash[String, String]) -> Hash[String, String]
  def tag_attributes(tags)
    tags.transform_keys { |key| "riffer.tag.#{key}" }
  end

  #--
  #: ((Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span), Riffer::Tools::Response) -> void
  def record_tool_outcome(span, result)
    error_type = result.error_type
    span.set_attribute("error.type", error_type.to_s) if error_type

    # A deliberate error Response is a handled outcome, so only one carrying the
    # exception it was folded from gets an error status.
    exception = result.exception
    if exception
      span.record_exception(exception)
      span.error!(exception.message)
    end

    capture_tool_result(span, result)
  end

  #--
  #: ((Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span), Riffer::Messages::Assistant::ToolCall) -> void
  def capture_tool_arguments(span, tool_call)
    return unless capture_tool_content?(span)

    span.set_attribute("gen_ai.tool.call.arguments", tool_call.arguments)
  end

  #--
  #: ((Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span), Riffer::Tools::Response) -> void
  def capture_tool_result(span, result)
    return unless capture_tool_content?(span)

    span.set_attribute("gen_ai.tool.call.result", result.content)
  end

  #--
  #: ((Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span)) -> bool
  def capture_tool_content?(span)
    Riffer.config.tracing.capture_messages && span.recording?
  end
end
