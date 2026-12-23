# frozen_string_literal: true
# rbs_inline: enabled

require "base64"

module Riffer::Agent::Run
  extend self

  REJECTED_FINISH_REASONS = %i[content_filter malformed_output].freeze #: Array[Symbol]
  private_constant :REJECTED_FINISH_REASONS

  # @rbs agent: Riffer::Agent
  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Riffer::Agent::Response
  def generate(agent:, prompt: nil, files: nil, tags: {})
    append_user_message(agent, prompt, files: files)
    run_loop(agent, tags: tags)
  end

  # @rbs agent: Riffer::Agent
  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs tags: Hash[(String | Symbol), untyped]
  # @rbs return: Enumerator[Riffer::StreamEvents::Base, Riffer::Agent::Response]
  def stream(agent:, prompt: nil, files: nil, tags: {})
    append_user_message(agent, prompt, files: files)
    # The enumerator body runs in its own fiber, where the fiber-local OTEL
    # context is empty — capture here so the run span parents to the caller's
    # trace.
    trace_context = Riffer::Tracing.current_context
    Enumerator.new do |stream_yielder|
      Riffer::Tracing.with_context(trace_context) { run_loop(agent, tags: tags, stream_yielder: stream_yielder) }
    end
  end

  private

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[(String | Symbol), untyped]?
  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs return: Riffer::Agent::Response
  def run_loop(agent, tags: {}, stream_yielder: nil)
    tags = default_tags(agent).merge(normalize_tags(tags))
    Riffer::Tracing.in_span(
      "invoke_agent #{agent.identifier}",
      attributes: run_span_attributes(agent, tags),
      kind: :internal,
    ) do |span|
      response = execute_run(agent, stream_yielder, tags)
      record_run_outcome(span, response)
      response
    rescue StandardError => e
      # The backend records the exception and error status on the re-raise;
      # error.type is the one semconv attribute it doesn't set.
      span.set_attribute("error.type", e.class.name)
      raise
    end
  end

  # @rbs agent: Riffer::Agent
  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs tags: Hash[String, String]
  # @rbs return: Riffer::Agent::Response
  def execute_run(agent, stream_yielder, tags = {})
    all_modifications = [] #: Array[Riffer::Guardrails::Modification]
    run_usage = nil #: Riffer::Providers::TokenUsage?
    run_steps = 0
    record_usage = lambda { |usage|
      track_token_usage(agent, usage)
      run_usage = sum_usage(run_usage, usage)
    }

    run_input_guardrails(agent, :before, stream_yielder, all_modifications, tags) do |tripwire|
      return tripwire_response(agent, stream_yielder, tripwire, all_modifications, steps: run_steps)
    end

    download_files(agent, tags)
    run_input_guardrails(agent, :after_files_download, stream_yielder, all_modifications, tags) do |tripwire|
      return tripwire_response(agent, stream_yielder, tripwire, all_modifications, steps: run_steps)
    end

    skills = agent.context.skills
    consumer_on_activate = skills&.on_activate
    on_tool_event = stream_yielder && ->(event) { stream_yielder << event }

    if stream_yielder && skills
      skills.on_activate = lambda { |name|
        consumer_on_activate&.call(name)
        stream_yielder << Riffer::StreamEvents::SkillActivation.new(name)
      }
    end

    begin
      step = agent.session.steps_since_last_user_message

      reason = catch(:riffer_interrupt) do
        execute_pending_tool_calls(agent, on_tool_event, record_usage, tags)

        loop do
          response = stream_yielder ? accumulate_streamed_response(agent, stream_yielder, tags) : call_llm(agent, tags)
          step += 1
          run_steps += 1
          record_usage.call(response.token_usage)

          processed_response = run_after_guardrails(
            agent,
            response,
            stream_yielder,
            all_modifications,
            tags,
          ) do |tripwire|
            return tripwire_response(
              agent,
              stream_yielder,
              tripwire,
              all_modifications,
              token_usage: run_usage,
              steps: run_steps,
            )
          end

          finish_reason = response.finish_reason
          # Never saved: its tool calls would count as pending on the next run, and later requests would resend it.
          if finish_reason && REJECTED_FINISH_REASONS.include?(finish_reason)
            return rejected_response(
              agent,
              processed_response,
              all_modifications,
              outcome: Riffer::Agent::Outcome.new(reason: finish_reason, detail: response.finish_reason_raw),
              token_usage: run_usage,
              steps: run_steps,
            )
          end

          agent.session.add(processed_response)

          break unless processed_response.has_tool_calls?

          max_steps = agent.config.max_steps
          throw :riffer_interrupt, Riffer::Agent::INTERRUPT_MAX_STEPS if max_steps && step >= max_steps

          execute_tool_calls(agent, processed_response, on_usage: record_usage, on_event: on_tool_event, tags: tags)
        end

        return final_response(agent, all_modifications, token_usage: run_usage, steps: run_steps)
      end

      stream_yielder << Riffer::StreamEvents::Interrupt.new(reason: reason) if stream_yielder
      final_response(
        agent,
        all_modifications,
        interrupted: true,
        interrupt_reason: reason,
        token_usage: run_usage,
        steps: run_steps,
      )
    ensure
      # The stream wiring must not outlive the run — a leaked lambda would push
      # later harness-side activations into a dead Enumerator::Yielder.
      skills.on_activate = consumer_on_activate if stream_yielder && skills
    end
  end

  # @rbs agent: Riffer::Agent
  # @rbs stream_yielder: Enumerator::Yielder
  # @rbs tags: Hash[String, String]
  # @rbs return: Riffer::Messages::Assistant
  def accumulate_streamed_response(agent, stream_yielder, tags = {})
    # Text deltas between two non-text events form one text part.
    parts = [] #: Array[String | Riffer::Messages::Assistant::ReasoningPart | Riffer::Messages::Assistant::ToolCall | Riffer::Messages::Assistant::ServerToolPart]
    final_text = nil #: String?
    accumulated_token_usage = nil #: Riffer::Providers::TokenUsage?
    accumulated_finish_reason = nil #: Symbol?
    accumulated_finish_reason_raw = nil #: String?
    accumulated_provider_metadata = {} #: Hash[String, String]
    accumulated_model = nil #: String?

    call_llm_stream(agent, tags).each do |event|
      stream_yielder << event

      case event
      when Riffer::StreamEvents::TextDelta
        last = parts.last
        # << rather than +=, which copies the whole buffer per delta (O(n^2)
        # over a stream).
        last.is_a?(String) ? last << event.content : parts << event.content.dup
      when Riffer::StreamEvents::TextDone
        final_text = event.content
      when Riffer::StreamEvents::ToolCallDone
        parts << Riffer::Messages::Assistant::ToolCall.new(
          call_id: event.call_id,
          name: event.name,
          arguments: event.arguments,
        )
      when Riffer::StreamEvents::ReasoningDone, Riffer::StreamEvents::ServerToolDone
        parts << event.part
      when Riffer::StreamEvents::TokenUsageDone
        accumulated_token_usage = event.token_usage
      when Riffer::StreamEvents::FinishReasonDone
        accumulated_finish_reason = event.finish_reason
        accumulated_finish_reason_raw = event.raw_finish_reason
        accumulated_model = event.model
      when Riffer::StreamEvents::ProviderMetadataDone
        accumulated_provider_metadata = accumulated_provider_metadata.merge(event.provider_metadata)
      end
    end

    Riffer::Messages::Assistant.new(
      parts: streamed_parts(parts, final_text),
      token_usage: accumulated_token_usage,
      finish_reason: accumulated_finish_reason,
      finish_reason_raw: accumulated_finish_reason_raw,
      provider_metadata: accumulated_provider_metadata,
      model: accumulated_model || agent.model_name,
    )
  end

  # TextDone is the adapter's authoritative full text, so it wins over the deltas.
  #
  # @rbs parts: Array[String
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  # @rbs final_text: String?
  # @rbs return: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  def streamed_parts(parts, final_text)
    streamed_text = parts.grep(String).join
    if final_text && final_text != streamed_text
      index = parts.index { |part| part.is_a?(String) } || parts.length
      parts = parts.grep_v(String)
      parts.insert(index, final_text)
    end

    parts.filter_map do |part|
      next part unless part.is_a?(String)

      Riffer::Messages::Assistant::TextPart.new(part) unless part.empty?
    end
  end

  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs new_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs return: void
  def record_modifications!(stream_yielder, all_modifications, new_modifications)
    all_modifications.concat(new_modifications)
    return unless stream_yielder

    new_modifications.each do |m|
      stream_yielder << Riffer::StreamEvents::GuardrailModification.new(m)
    end
  end

  # @rbs agent: Riffer::Agent
  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs tripwire: Riffer::Guardrails::Tripwire
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs steps: Integer
  # @rbs return: Riffer::Agent::Response
  def tripwire_response(agent, stream_yielder, tripwire, all_modifications, token_usage: nil, steps: 0)
    stream_yielder << Riffer::StreamEvents::GuardrailTripwire.new(tripwire) if stream_yielder
    build_response(
      agent,
      "",
      outcome: Riffer::Agent::Outcome.new(reason: :guardrail_blocked, detail: tripwire.reason),
      tripwire: tripwire,
      modifications: all_modifications,
      token_usage: token_usage,
      steps: steps,
    )
  end

  # The outcome comes from the provider's response, since a guardrail may return a message without its finish reason.
  #
  # @rbs agent: Riffer::Agent
  # @rbs message: Riffer::Messages::Assistant
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs outcome: Riffer::Agent::Outcome
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs steps: Integer
  # @rbs return: Riffer::Agent::Response
  def rejected_response(agent, message, all_modifications, outcome:, token_usage:, steps:)
    build_response(
      agent,
      message.content,
      outcome: outcome,
      modifications: all_modifications,
      reasoning: message.reasoning,
      model: message.model,
      token_usage: token_usage,
      steps: steps,
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs interrupted: bool
  # @rbs interrupt_reason: (String | Symbol)?
  # @rbs **extra: untyped
  # @rbs return: Riffer::Agent::Response
  def final_response(agent, all_modifications, interrupted: false, interrupt_reason: nil, **extra)
    message = agent.session.final_assistant_message
    result = agent.structured_output && structured_output_result(agent, message)
    build_response(
      agent,
      result&.json || message&.content || "",
      outcome: final_outcome(message, result, interrupted: interrupted, interrupt_reason: interrupt_reason),
      modifications: all_modifications,
      reasoning: message&.reasoning || [],
      structured_output: result&.object,
      model: message&.model,
      **extra,
    )
  end

  # @rbs message: Riffer::Messages::Assistant?
  # @rbs result: Riffer::Agent::StructuredOutput::Result?
  # @rbs interrupted: bool
  # @rbs interrupt_reason: (String | Symbol)?
  # @rbs return: Riffer::Agent::Outcome
  def final_outcome(message, result, interrupted:, interrupt_reason:)
    finish_reason = message&.finish_reason
    # Precedence follows the order things happened: a stopped loop beats the
    # provider's finish reason, which beats schema validation of the content.
    if interrupted && interrupt_reason == Riffer::Agent::INTERRUPT_MAX_STEPS
      Riffer::Agent::Outcome.new(reason: :max_steps)
    elsif interrupted
      Riffer::Agent::Outcome.new(reason: :interrupted, detail: interrupt_reason&.to_s)
    elsif finish_reason && !Riffer::Agent::Outcome::NORMAL_FINISH_REASONS.include?(finish_reason)
      Riffer::Agent::Outcome.new(reason: finish_reason, detail: message&.finish_reason_raw)
    elsif result&.failure?
      Riffer::Agent::Outcome.new(reason: :invalid_structured_output, detail: result.error)
    else
      Riffer::Agent::Outcome.new(reason: :completed)
    end
  end

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[String, String]
  # @rbs return: Riffer::Messages::Assistant
  def call_llm(agent, tags = {})
    agent.provider.generate_text(
      messages: agent.session.messages,
      model: agent.model_name,
      tools: agent.tools,
      **merged_model_options(agent, tags),
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[String, String]
  # @rbs return: Enumerator[Riffer::StreamEvents::Base, void]
  def call_llm_stream(agent, tags = {})
    agent.provider.stream_text(
      messages: agent.session.messages,
      model: agent.model_name,
      tools: agent.tools,
      **merged_model_options(agent, tags),
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs assistant_message: Riffer::Messages::Assistant
  # @rbs on_usage: ^(Riffer::Providers::TokenUsage?) -> void
  # @rbs tool_calls: Array[Riffer::Messages::Assistant::ToolCall]
  # @rbs on_event: (^(Riffer::StreamEvents::Base) -> void)?
  # @rbs tags: Hash[String, String]
  # @rbs return: void
  def execute_tool_calls(
    agent,
    assistant_message,
    on_usage:,
    tool_calls: assistant_message.tool_calls,
    on_event: nil,
    tags: {}
  )
    return if tool_calls.empty?

    # Only from earlier turns: the model made every call in this one before seeing any of its loads, even when a
    # resumed turn already has some of its results in the session.
    earlier = agent.session.messages.take_while { |message| !message.equal?(assistant_message) }
    loaded = loaded_tools(earlier, agent.deferred_tools)

    results = agent.tool_runtime.execute(
      tool_calls,
      tools: agent.tools + loaded,
      context: agent.context,
      assistant_message: assistant_message,
      tags: tags,
      on_event: on_event,
    ).to_h { |tool_call, result| [tool_call, reject_invalid_load(agent, result)] }

    tool_messages = tool_calls.filter_map do |tool_call|
      result = results.fetch(tool_call, nil)
      next unless result

      Riffer::Messages::Tool.new(
        result.content,
        tool_call_id: tool_call.call_id,
        name: tool_call.name,
        error: result.error_message,
        error_type: result.error_type,
        loaded_tools: result.loaded_tools.map { |tool| Riffer::Messages::Tool::LoadedTool.from_tool(tool) },
        token_usage: result.token_usage,
      )
    end
    tool_messages.each { |message| on_usage.call(message.token_usage) }

    # Every call in the batch has already run, so an on_message interrupt waits until all their results are recorded:
    # a result left out would look pending and run its tool again on resume.
    interrupts = tool_messages.filter_map { |message| interruption { agent.session.add(message) } }
    throw :riffer_interrupt, interrupts.first.fetch(:reason) unless interrupts.empty?
  end

  # @rbs &: () -> void
  # @rbs return: {reason: untyped}?
  def interruption
    reason = catch(:riffer_interrupt) do
      yield
      return nil
    end
    { reason: reason }
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Array[singleton(Riffer::Tool)]
  def loaded_tools(messages, deferred_tools)
    return [] if deferred_tools.empty?

    tool_messages = messages.grep(Riffer::Messages::Tool) #: Array[Riffer::Messages::Tool]
    names = tool_messages.reject(&:error?).flat_map(&:loaded_tools).map(&:name)
    # By name, since an agent rebuilt with +from_h+ holds body-less shells rather than the original classes.
    deferred_tools.select { |tool| names.include?(tool.name) }
  end

  # @rbs agent: Riffer::Agent
  # @rbs result: Riffer::Tools::Response
  # @rbs return: Riffer::Tools::Response
  def reject_invalid_load(agent, result)
    invalid = result.loaded_tools.map(&:name) - agent.deferred_tools.map(&:name)
    return result if invalid.empty?

    Riffer::Tools::Response.error(
      "Cannot load #{invalid.join(', ')}: only this agent's deferred tools can be loaded",
      type: :invalid_tool_load,
      token_usage: result.token_usage,
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs on_event: (^(Riffer::StreamEvents::Base) -> void)?
  # @rbs on_usage: ^(Riffer::Providers::TokenUsage?) -> void
  # @rbs tags: Hash[String, String]
  # @rbs return: void
  def execute_pending_tool_calls(agent, on_event, on_usage, tags = {})
    assistant_message, pending = agent.session.pending_tool_calls
    return unless assistant_message

    execute_tool_calls(
      agent,
      assistant_message,
      on_usage: on_usage,
      tool_calls: pending,
      on_event: on_event,
      tags: tags,
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs phase: Symbol
  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs tags: Hash[String, String]
  # @rbs &: (Riffer::Guardrails::Tripwire) -> void
  # @rbs return: void
  def run_input_guardrails(agent, phase, stream_yielder, all_modifications, tags = {})
    guardrails = agent.config.guardrails_for(phase)
    return if guardrails.empty?

    runner = Riffer::Guardrails::Runner.new(guardrails, phase: phase, context: agent.context, tags: tags)
    processed_messages, tripwire, modifications = runner.run(agent.session.messages)
    agent.session.set(processed_messages) unless tripwire
    record_modifications!(stream_yielder, all_modifications, modifications)
    yield tripwire if tripwire
  end

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[String, String]
  # @rbs return: void
  def download_files(agent, tags)
    user_messages = agent.session.messages.grep(Riffer::Messages::User) #: Array[Riffer::Messages::User]
    pending = {} #: Hash[Riffer::Messages::User::FilePart, Symbol]
    user_messages.flat_map(&:files).each do |file|
      delivery = agent.provider.file_delivery(file)
      pending[file] = delivery if file.missing_data_for?(delivery)
    end
    return if pending.empty?

    files_config = Riffer.config.files
    raise Riffer::FileDownloadsDisabledError, "File attachments are disabled" unless files_config.allow_downloads

    Riffer::Tracing.in_span(
      "download_files",
      attributes: { "riffer.files.count" => pending.size }.merge(tag_attributes(tags)),
      kind: :internal,
    ) do |span|
      contents = files_config.downloader.call(pending.keys)
      pending.each_with_index do |(file, delivery), index|
        raw = contents.fetch(index)
        delivery == :base64 ? file.cache_downloaded_data(Base64.strict_encode64(raw)) : file.cache_data_bytes(raw)
      end
    rescue StandardError => e
      span.set_attribute("error.type", e.class.name)
      raise
    end
  end

  # @rbs agent: Riffer::Agent
  # @rbs response: Riffer::Messages::Assistant
  # @rbs stream_yielder: Enumerator::Yielder?
  # @rbs all_modifications: Array[Riffer::Guardrails::Modification]
  # @rbs tags: Hash[String, String]
  # @rbs &: (Riffer::Guardrails::Tripwire) -> void
  # @rbs return: untyped
  def run_after_guardrails(agent, response, stream_yielder, all_modifications, tags = {})
    guardrails = agent.config.guardrails_for(:after)
    return response if guardrails.empty?

    runner = Riffer::Guardrails::Runner.new(guardrails, phase: :after, context: agent.context, tags: tags)
    processed_response, tripwire, modifications = runner.run(response, messages: agent.session.messages)

    response_index = agent.session.messages.length
    modifications.each { |m| m.message_indices.map! { response_index } }

    record_modifications!(stream_yielder, all_modifications, modifications)
    yield tripwire if tripwire

    processed_response
  end

  # @rbs agent: Riffer::Agent
  # @rbs message: Riffer::Messages::Assistant?
  # @rbs return: Riffer::Agent::StructuredOutput::Result?
  def structured_output_result(agent, message)
    return unless message

    agent.structured_output&.parse_and_validate(message.content)
  end

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[String, String]
  # @rbs return: Hash[Symbol, untyped]
  def merged_model_options(agent, tags = {})
    opts = agent.config.model_options.dup
    opts[:structured_output] = agent.structured_output if agent.structured_output
    opts[:riffer_catalog_key] = "#{agent.provider_name}/#{agent.model_name}" if agent.config.provider
    reasoning = agent.config.reasoning
    opts[:riffer_reasoning_level] = reasoning if reasoning
    strategy = agent.config.deferred_tools_strategy
    # The gateway strategy goes on even once the agent defers nothing, since the history may have gone through it.
    unless agent.deferred_tools.empty? && strategy == :native
      opts[:deferred_tools] = agent.deferred_tools
      opts[:riffer_deferred_tools_strategy] = strategy
    end
    # Providers extract :tags for native request metadata; it never reaches an
    # SDK call verbatim.
    opts[:tags] = tags unless tags.empty?
    opts
  end

  # @rbs agent: Riffer::Agent
  # @rbs return: Hash[String, String]
  def default_tags(agent)
    { "kind" => "agent", "agent" => agent.identifier }
  end

  # @rbs agent: Riffer::Agent
  # @rbs content: String
  # @rbs outcome: Riffer::Agent::Outcome
  # @rbs tripwire: Riffer::Guardrails::Tripwire?
  # @rbs modifications: Array[Riffer::Guardrails::Modification]
  # @rbs reasoning: Array[Riffer::Messages::Assistant::ReasoningPart]
  # @rbs structured_output: Hash[Symbol, untyped]?
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs steps: Integer
  # @rbs model: String?
  # @rbs return: Riffer::Agent::Response
  def build_response(
    agent,
    content,
    outcome:,
    tripwire: nil,
    modifications: [],
    reasoning: [],
    structured_output: nil,
    token_usage: nil,
    steps: 0,
    model: nil
  )
    messages = agent.session.messages
    Riffer::Agent::Response.new(
      content,
      outcome: outcome,
      tripwire: tripwire,
      modifications: modifications,
      reasoning: reasoning,
      structured_output: structured_output,
      messages: messages.frozen? ? messages : messages.dup.freeze,
      token_usage: token_usage,
      steps: steps,
      model: model,
    )
  end

  # @rbs agent: Riffer::Agent
  # @rbs prompt: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs return: void
  def append_user_message(agent, prompt, files: nil)
    # The provider needs text to anchor the attachments.
    raise Riffer::ArgumentError, "files: requires a prompt" if files && !files.empty? && prompt.nil?
    return unless prompt

    file_parts = (files || []).map { |f| Riffer::Messages::User::FilePart.from_hash(f) }
    agent.session.add(Riffer::Messages::User.new(prompt, files: file_parts), silent: true)
  end

  # @rbs agent: Riffer::Agent
  # @rbs usage: Riffer::Providers::TokenUsage?
  # @rbs return: void
  def track_token_usage(agent, usage)
    return unless usage

    agent.context.token_usage = sum_usage(agent.context.token_usage, usage)
  end

  # @rbs current: Riffer::Providers::TokenUsage?
  # @rbs usage: Riffer::Providers::TokenUsage?
  # @rbs return: Riffer::Providers::TokenUsage?
  def sum_usage(current, usage)
    return current unless usage

    current ? current + usage : usage
  end

  # @rbs agent: Riffer::Agent
  # @rbs tags: Hash[String, String]
  # @rbs return: Hash[String, untyped]
  def run_span_attributes(agent, tags = {})
    {
      "gen_ai.operation.name" => "invoke_agent",
      "gen_ai.agent.name" => agent.identifier,
      "gen_ai.provider.name" => agent.provider.class.semconv_provider_name,
      "gen_ai.request.model" => agent.model_name,
    }.merge(tag_attributes(tags))
  end

  # @rbs tags: Hash[(String | Symbol), untyped]?
  # @rbs return: Hash[String, String]
  def normalize_tags(tags)
    return {} if tags.nil?

    result = {} #: Hash[String, String]
    tags.each do |key, value|
      next if value.nil?

      result[key.to_s] = value.to_s
    end
    result
  end

  # @rbs tags: Hash[String, String]
  # @rbs return: Hash[String, String]
  def tag_attributes(tags)
    tags.transform_keys { |key| "riffer.tag.#{key}" }
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs response: Riffer::Agent::Response
  # @rbs return: void
  def record_run_outcome(span, response)
    span.set_attribute("riffer.steps", response.steps)
    Riffer::Tracing.record_usage(span, response.token_usage)

    outcome = response.outcome
    span.set_attribute("riffer.outcome.reason", outcome.reason.to_s)
    detail = outcome.detail
    span.set_attribute("riffer.outcome.detail", detail) if detail
    interrupt_reason = interrupt_reason_attribute(outcome)
    span.set_attribute("riffer.interrupt.reason", interrupt_reason) if interrupt_reason

    tripwire = response.tripwire
    return unless tripwire

    identifier = Riffer::Helpers::Identifier.for(tripwire.guardrail)
    span.set_attribute("riffer.tripwire.guardrail", identifier) unless identifier.empty?
    span.set_attribute("riffer.tripwire.reason", tripwire.reason)
    span.set_attribute("riffer.tripwire.phase", tripwire.phase.to_s)
  end

  # @rbs outcome: Riffer::Agent::Outcome
  # @rbs return: String?
  def interrupt_reason_attribute(outcome)
    case outcome.reason
    when :max_steps then Riffer::Agent::INTERRUPT_MAX_STEPS.to_s
    when :interrupted then outcome.detail
    end
  end
end
