# frozen_string_literal: true

require "test_helper"

describe Riffer::Tools::Runtime do
  let(:weather_tool_class) do
    stub_tool("WeatherTool") do
      description "Gets the weather"

      params do
        required :city, :string
      end

      def call(context:, city:)
        text("Weather in #{city}: 20 degrees")
      end
    end
  end

  let(:slow_tool_class) do
    stub_tool("SlowTool") do
      description "A slow tool"
      timeout 0.01

      def call(context:, **)
        sleep 0.02
        text("done")
      end
    end
  end

  let(:tools) { [weather_tool_class] }
  let(:context) { nil }

  def make_tool_call(name:, arguments: "{}", call_id: "call_1")
    Riffer::Messages::Assistant::ToolCall.new(
      call_id: call_id,
      name: name,
      arguments: arguments,
    )
  end

  def execute_single(runtime, tool_call, tools:, context:)
    results = runtime.execute([tool_call], tools: tools, context: context)
    results[0][1]
  end

  describe "#initialize" do
    it "raises NotImplementedError when instantiated directly" do
      expect do
        Riffer::Tools::Runtime.new(runner: Riffer::Runner::Sequential.new)
      end.must_raise NotImplementedError
    end
  end

  describe "#execute" do
    it "dispatches to correct tool and returns response" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      result = execute_single(runtime, tool_call, tools: tools, context: context)

      expect(result).must_be_instance_of Riffer::Tools::Response
      expect(result.content).must_equal "Weather in Toronto: 20 degrees"
      expect(result.success?).must_equal true
    end

    it "returns error response for unknown tool" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "nonexistent", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: tools, context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :unknown_tool
      expect(result.content).must_match(/Unknown tool 'nonexistent'/)
    end

    it "returns error response for validation failure" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "weather_tool", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: tools, context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :validation_error
    end

    it "returns error response for timeout" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "slow_tool", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: [slow_tool_class], context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :timeout_error
    end

    it "returns error response for validation failure on malformed JSON arguments" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":')

      result = execute_single(runtime, tool_call, tools: tools, context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :validation_error
      expect(result.content).must_match(/\AInvalid JSON in tool arguments: .+\. Received: \{"city":\z/)
    end

    it "returns error response for validation failure on non-object JSON arguments" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "weather_tool", arguments: "[1,2]")

      result = execute_single(runtime, tool_call, tools: tools, context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :validation_error
      expect(result.content).must_equal "Invalid tool arguments: expected an object, got Array. Received: [1,2]"
    end

    it "returns unhandled_error response for RuntimeError" do
      error_tool = stub_tool("ErrorTool") do
        description "Raises an error"

        def call(context:, **)
          raise "Something went wrong"
        end
      end

      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "error_tool", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: [error_tool], context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :unhandled_error
      expect(result.content).must_equal "Error executing tool: RuntimeError: Something went wrong"
    end

    it "returns error response for ToolExecutionError" do
      error_tool = stub_tool("ToolExecErrorTool") do
        description "Raises a ToolExecutionError"

        def call(context:, **)
          raise Riffer::ToolExecutionError, "Expected failure"
        end
      end

      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "tool_exec_error_tool", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: [error_tool], context: context)

      expect(result.error?).must_equal true
      expect(result.error_type).must_equal :execution_error
      expect(result.content).must_equal "Expected failure"
    end

    it "returns unhandled_error response for NoMethodError, carrying the exception" do
      buggy_tool = stub_tool("BuggyTool") do
        description "Has a bug"

        def call(context:, **)
          nil.nonexistent_method
        end
      end

      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "buggy_tool", arguments: "{}")

      result = execute_single(runtime, tool_call, tools: [buggy_tool], context: context)

      expect(result.error_type).must_equal :unhandled_error
      expect(result.exception).must_be_instance_of NoMethodError
    end

    it "returns [tool_call, response] pairs in order" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tc1 = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}', call_id: "1")
      tc2 = make_tool_call(name: "weather_tool", arguments: '{"city":"London"}', call_id: "2")

      results = runtime.execute([tc1, tc2], tools: tools, context: context)

      expect(results.length).must_equal 2
      expect(results[0][0]).must_equal tc1
      expect(results[0][1].content).must_equal "Weather in Toronto: 20 degrees"
      expect(results[1][0]).must_equal tc2
      expect(results[1][1].content).must_equal "Weather in London: 20 degrees"
    end

    describe "with deferred tools on the context" do
      let(:context) { Riffer::Agent::Context.new.tap { |ctx| ctx.deferred_tools = [slow_tool_class] } }

      it "refuses a call to a deferred tool not in tools:, keeping results in call order" do
        tool_calls = [
          make_tool_call(name: "slow_tool", call_id: "1"),
          make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}', call_id: "2"),
        ]

        results = Riffer::Tools::Runtime::Inline.new.execute(tool_calls, tools: tools, context: context)

        expect(results.map { |tool_call, result| [tool_call.call_id, result.error_type] }).
          must_equal [["1", :tool_not_loaded], ["2", nil]]
        expect(results[0][1].content).must_equal "Tool 'slow_tool' has not been loaded"
      end

      it "returns unknown_tool for a tool that is neither in tools: nor deferred" do
        tool_call = make_tool_call(name: "nonexistent")

        result = execute_single(Riffer::Tools::Runtime::Inline.new, tool_call, tools: tools, context: context)

        expect(result.error_type).must_equal :unknown_tool
      end

      it "returns the refusal through around_tool_call" do
        seen = []
        runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
          define_method(:around_tool_call) do |tool_call, **, &block|
            block.call.tap { |result| seen << [tool_call.name, result.error_type] }
          end
        end

        runtime_class.new.execute([make_tool_call(name: "slow_tool")], tools: tools, context: context)

        expect(seen).must_equal [["slow_tool", :tool_not_loaded]]
      end
    end
  end

  describe "#execute with on_event" do
    let(:paced_tool_class) do
      stub_tool("PacedTool") do
        description "Sleeps for the given seconds"

        params do
          required :seconds, :number
        end

        def call(context:, seconds:)
          sleep seconds
          text("slept #{seconds}")
        end
      end
    end

    let(:tool_calls) do
      [
        make_tool_call(name: "paced_tool", arguments: '{"seconds":0.1}', call_id: "slow"),
        make_tool_call(name: "paced_tool", arguments: '{"seconds":0}', call_id: "fast"),
      ]
    end

    def collect_events(runtime, tool_calls, tools:, context: nil)
      events = []
      results = runtime.execute(tool_calls, tools: tools, context: context, on_event: ->(event) { events << event })
      [events, results]
    end

    it "sends a start and a done event for a call" do
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      events, = collect_events(Riffer::Tools::Runtime::Inline.new, [tool_call], tools: tools)
      start, done = events

      expect(events.map(&:class)).
        must_equal [Riffer::StreamEvents::ToolExecutionStart, Riffer::StreamEvents::ToolExecutionDone]
      expect(start.to_h).must_equal({ role: :tool, call_id: "call_1", name: "weather_tool",
                                      arguments: '{"city":"Toronto"}', })
      expect(done.to_h.except(:duration)).must_equal(
        {
          role: :tool,
          call_id: "call_1",
          name: "weather_tool",
          arguments: '{"city":"Toronto"}',
          content: "Weather in Toronto: 20 degrees",
          error: nil,
          error_type: nil,
          token_usage: nil,
        },
      )
      expect(done.duration).must_be :>=, 0
    end

    it "times the call" do
      tool_call = make_tool_call(name: "paced_tool", arguments: '{"seconds":0.05}')

      events, = collect_events(Riffer::Tools::Runtime::Inline.new, [tool_call], tools: [paced_tool_class])

      expect(events.last.duration).must_be :>=, 0.05
    end

    it "sends the pair for calls riffer refuses" do
      context = Riffer::Agent::Context.new.tap { |ctx| ctx.deferred_tools = [slow_tool_class] }
      tool_calls = [make_tool_call(name: "nonexistent", call_id: "1"), make_tool_call(name: "slow_tool", call_id: "2")]

      events, = collect_events(Riffer::Tools::Runtime::Inline.new, tool_calls, tools: tools, context: context)
      done = events.grep(Riffer::StreamEvents::ToolExecutionDone)

      expect(events.grep(Riffer::StreamEvents::ToolExecutionStart).map(&:call_id)).must_equal %w[1 2]
      expect(done.map { |event| [event.call_id, event.error_type] }).
        must_equal [["1", :unknown_tool], ["2", :tool_not_loaded]]
      expect(done.first.error).must_equal "Unknown tool 'nonexistent'"
    end

    it "returns the results unchanged" do
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      _, results = collect_events(Riffer::Tools::Runtime::Inline.new, [tool_call], tools: tools)

      expect(results.map { |call, result| [call, result.content] }).
        must_equal [[tool_call, "Weather in Toronto: 20 degrees"]]
    end

    runtime_classes = {
      "Inline" => Riffer::Tools::Runtime::Inline,
      "Threaded" => Riffer::Tools::Runtime::Threaded,
      "Fibers" => Riffer::Tools::Runtime::Fibers,
    }

    runtime_classes.each do |runtime_name, runtime_class|
      describe "on the #{runtime_name} runtime" do
        it "sends each call's start before its done" do
          events, = collect_events(runtime_class.new, tool_calls, tools: [paced_tool_class])

          ordered = tool_calls.map(&:call_id).map do |call_id|
            start = events.index { |e| e.is_a?(Riffer::StreamEvents::ToolExecutionStart) && e.call_id == call_id }
            done = events.index { |e| e.is_a?(Riffer::StreamEvents::ToolExecutionDone) && e.call_id == call_id }
            start < done
          end

          expect(ordered).must_equal [true, true]
        end

        it "calls on_event on the caller's thread and fiber" do
          callers = []
          caller_fiber = Fiber.current

          runtime_class.new.execute(
            tool_calls,
            tools: [paced_tool_class],
            context: nil,
            on_event: ->(_event) { callers << Fiber.current.equal?(caller_fiber) },
          )

          expect(callers).must_equal [true, true, true, true]
        end

        it "re-raises an error from around the call" do
          raising_runtime_class = Class.new(runtime_class) do
            define_method(:around_tool_call) { |*, **| raise ArgumentError, "host boom" }
          end

          error = expect do
            collect_events(raising_runtime_class.new, tool_calls, tools: [paced_tool_class])
          end.must_raise ArgumentError

          expect(error.message).must_equal "host boom"
        end
      end
    end

    runtime_classes.except("Inline").each do |runtime_name, runtime_class|
      it "sends a fast call's done before a slow call's on the #{runtime_name} runtime" do
        events, = collect_events(runtime_class.new, tool_calls, tools: [paced_tool_class])

        expect(events.grep(Riffer::StreamEvents::ToolExecutionDone).map(&:call_id)).must_equal %w[fast slow]
      end

      it "hands a done event on before the batch ends on the #{runtime_name} runtime" do
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        fast_done_at = nil

        runtime_class.new.execute(
          [
            make_tool_call(name: "paced_tool", arguments: '{"seconds":0.2}', call_id: "slow"),
            make_tool_call(name: "paced_tool", arguments: '{"seconds":0}', call_id: "fast"),
          ],
          tools: [paced_tool_class],
          context: nil,
          on_event: lambda { |event|
            if event.is_a?(Riffer::StreamEvents::ToolExecutionDone) && event.call_id == "fast"
              fast_done_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            end
          },
        )
        batch_ended_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        expect(fast_done_at - started_at).must_be :<, batch_ended_at - started_at - 0.1
      end

      it "waits for the calls in flight when the consumer stops early on the #{runtime_name} runtime" do
        finished = Thread::Queue.new
        counting_tool_class = stub_tool("CountingTool") do
          description "Sleeps, then records that it finished"

          define_method(:call) do |context:|
            sleep 0.05
            finished << true
            text("done")
          end
        end
        calls = [make_tool_call(name: "counting_tool", call_id: "1"),
                 make_tool_call(name: "counting_tool", call_id: "2"),]

        catch(:stop_reading) do
          runtime_class.new.execute(
            calls,
            tools: [counting_tool_class],
            context: nil,
            on_event: ->(_event) { throw :stop_reading },
          )
        end

        expect(finished.size).must_equal 2
      end
    end
  end

  describe "#around_tool_call" do
    it "yields by default" do
      runtime = Riffer::Tools::Runtime::Inline.new
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      results = runtime.execute([tool_call], tools: tools, context: context)

      expect(results[0][1].content).must_equal "Weather in Toronto: 20 degrees"
    end

    it "can be overridden in a subclass" do
      log = []
      runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |tool_call, **, &block|
          log << "before:#{tool_call.name}"
          result = block.call
          log << "after:#{tool_call.name}"
          result
        end
      end

      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      runtime_class.new.execute([tool_call], tools: tools, context: context)

      expect(log).must_equal ["before:weather_tool", "after:weather_tool"]
    end

    it "is inherited by subclasses" do
      log = []
      parent = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |_tool_call, **, &block|
          log << "parent"
          block.call
        end
      end

      child = Class.new(parent)
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      child.new.execute([tool_call], tools: tools, context: context)

      expect(log).must_equal ["parent"]
    end

    it "allows subclass to override" do
      log = []
      parent = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |_, **, &block|
          log << "parent"
          block.call
        end
      end

      child = Class.new(parent) do
        define_method(:around_tool_call) do |_, **, &block|
          log << "child"
          block.call
        end
      end

      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      child.new.execute([tool_call], tools: tools, context: context)

      expect(log).must_equal ["child"]
    end

    it "forwards assistant_message to the hook" do
      seen = []
      runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |_tool_call, context:, assistant_message: nil, &block|
          seen << assistant_message
          block.call
        end
      end

      assistant = Riffer::Messages::Assistant.new("here you go", tool_calls: [])
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      runtime_class.new.execute([tool_call], tools: tools, context: context, assistant_message: assistant)

      expect(seen).must_equal [assistant]
    end

    it "defaults assistant_message to nil when not supplied" do
      seen = []
      runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |_tool_call, context:, assistant_message: nil, &block|
          seen << assistant_message
          block.call
        end
      end

      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      runtime_class.new.execute([tool_call], tools: tools, context: context)

      expect(seen).must_equal [nil]
    end
  end

  describe "#dispatch_tool_call" do
    it "forwards assistant_message to overrides" do
      seen = []
      runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:dispatch_tool_call) do |_tool_call, tools:, context:, assistant_message: nil|
          seen << assistant_message
          Riffer::Tools::Response.text("ok")
        end
      end

      assistant = Riffer::Messages::Assistant.new("calling tool", tool_calls: [])
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')
      runtime_class.new.execute([tool_call], tools: tools, context: context, assistant_message: assistant)

      expect(seen).must_equal [assistant]
    end
  end

  describe "tracing" do
    before do
      skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
      Riffer.config.tracing.enabled = true
      @exporter = install_in_memory_tracer_provider
    end

    after do
      Riffer.config.tracing.enabled = true
      Riffer.config.tracing.capture_messages = false
      Riffer.config.tracing.backend = nil
    end

    let(:buggy_tool_class) do
      stub_tool("BuggyTool") do
        description "Has a bug"

        def call(context:, **)
          nil.nonexistent_method
        end
      end
    end

    let(:tool_call) { make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}') }

    let(:enriching_runtime_class) do
      Class.new(Riffer::Tools::Runtime::Inline) do
        define_method(:around_tool_call) do |_tool_call, **, &block|
          Riffer::Tracing.in_span("host_tool_work") { block.call }
        end
      end
    end

    let(:tool_class) do
      stub_tool("IntegrationTool") do
        description "Traced tool"
        def call(context:)
          text("done")
        end
      end
    end

    let(:agent_class_with_tools) do
      tc = tool_class
      stub_agent do
        identifier "traced-agent"
        model "mock/riffer-1"
        uses_tools [tc]
      end
    end

    def tool_spans
      @exporter.finished_spans.select { |span| span.name.start_with?("execute_tool") }
    end

    def tool_span
      tool_spans.first
    end

    def assert_parents_under_host(runtime)
      tool_calls = Array.new(3) do |i|
        make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}', call_id: "cid_#{i}")
      end

      Riffer::Tracing.in_span("host") do
        runtime.execute(tool_calls, tools: [weather_tool_class], context: nil)
      end

      host = @exporter.finished_spans.find { |span| span.name == "host" }
      spans = tool_spans

      expect(spans.length).must_equal 3
      spans.each do |span|
        expect(span.parent_span_id).must_equal host.span_id
        expect(span.trace_id).must_equal host.trace_id
      end
    end

    describe "span shape" do
      before do
        runtime = Riffer::Tools::Runtime::Inline.new
        tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}', call_id: "tc_42")
        runtime.execute([tool_call], tools: [weather_tool_class], context: nil)
      end

      it "names the span after the tool" do
        expect(tool_span.name).must_equal "execute_tool weather_tool"
      end

      it "marks the span as internal" do
        expect(tool_span.kind).must_equal :internal
      end

      it "sets the tool attributes" do
        attributes = tool_span.attributes.slice("gen_ai.operation.name", "gen_ai.tool.name", "gen_ai.tool.call.id")

        expect(attributes).must_equal(
          {
            "gen_ai.operation.name" => "execute_tool",
            "gen_ai.tool.name" => "weather_tool",
            "gen_ai.tool.call.id" => "tc_42",
          },
        )
      end

      it "leaves the span status unset on success" do
        expect(tool_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      end
    end

    describe "returned error responses" do
      before do
        runtime = Riffer::Tools::Runtime::Inline.new
        tool_call = make_tool_call(name: "weather_tool", arguments: "{}")
        runtime.execute([tool_call], tools: [weather_tool_class], context: nil)
      end

      it "records error.type from the response error type" do
        expect(tool_span.attributes["error.type"]).must_equal "validation_error"
      end

      it "keeps the span status unset (handled outcome)" do
        expect(tool_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      end
    end

    describe "unhandled error responses" do
      before do
        runtime = Riffer::Tools::Runtime::Inline.new
        runtime.execute([make_tool_call(name: "buggy_tool")], tools: [buggy_tool_class], context: nil)
      end

      it "records error.type from the response error type" do
        expect(tool_span.attributes["error.type"]).must_equal "unhandled_error"
      end

      it "marks the span status as error" do
        expect(tool_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
      end

      it "records the exception on the span" do
        event = tool_span.events.find { |e| e.name == "exception" }

        expect(event.attributes["exception.type"]).must_equal "NoMethodError"
      end
    end

    describe "a refused call to an unloaded deferred tool" do
      before do
        context = Riffer::Agent::Context.new.tap { |ctx| ctx.deferred_tools = [weather_tool_class] }
        Riffer::Tools::Runtime::Inline.new.execute([tool_call], tools: [], context: context)
      end

      it "records error.type tool_not_loaded" do
        expect(tool_span.attributes["error.type"]).must_equal "tool_not_loaded"
      end

      it "keeps the span status unset (handled outcome)" do
        expect(tool_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      end
    end

    describe "host code raising around the tool call" do
      before do
        runtime_class = Class.new(Riffer::Tools::Runtime::Inline) do
          define_method(:around_tool_call) { |_tool_call, **| raise IOError, "hook exploded" }
        end

        begin
          runtime_class.new.execute([tool_call], tools: [weather_tool_class], context: nil)
        rescue IOError
          # swallow the re-raise — the recorded span is the subject under test
        end
      end

      it "records error.type from the exception class" do
        expect(tool_span.attributes["error.type"]).must_equal "IOError"
      end

      it "marks the span status as error" do
        expect(tool_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
      end
    end

    it "omits arguments and result by default" do
      Riffer::Tools::Runtime::Inline.new.execute([tool_call], tools: [weather_tool_class], context: nil)

      expect(tool_span.attributes).wont_include "gen_ai.tool.call.arguments"
      expect(tool_span.attributes).wont_include "gen_ai.tool.call.result"
    end

    it "captures the raw arguments and result when enabled" do
      Riffer.config.tracing.capture_messages = true
      Riffer::Tools::Runtime::Inline.new.execute([tool_call], tools: [weather_tool_class], context: nil)

      expect(tool_span.attributes["gen_ai.tool.call.arguments"]).must_equal '{"city":"Toronto"}'
      expect(tool_span.attributes["gen_ai.tool.call.result"]).must_equal "Weather in Toronto: 20 degrees"
    end

    it "emits no span and still runs the tool" do
      Riffer.config.tracing.enabled = false
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      results = Riffer::Tools::Runtime::Inline.new.execute([tool_call], tools: [weather_tool_class], context: nil)

      expect(@exporter.finished_spans).must_be_empty
      expect(results[0][1].content).must_equal "Weather in Toronto: 20 degrees"
    end

    it "parents to the active span under the Inline runtime" do
      assert_parents_under_host(Riffer::Tools::Runtime::Inline.new)
    end

    it "parents to the active span across the Threaded runtime's thread boundary" do
      assert_parents_under_host(Riffer::Tools::Runtime::Threaded.new(max_concurrency: 3))
    end

    it "parents to the active span across the Fibers runtime's fiber boundary" do
      assert_parents_under_host(Riffer::Tools::Runtime::Fibers.new)
    end

    it "nests host spans under execute_tool, which nests under the active span" do
      tool_call = make_tool_call(name: "weather_tool", arguments: '{"city":"Toronto"}')

      Riffer::Tracing.in_span("invoke_agent_stub") do
        enriching_runtime_class.new.execute([tool_call], tools: [weather_tool_class], context: nil)
      end

      agent = @exporter.finished_spans.find { |span| span.name == "invoke_agent_stub" }
      host = @exporter.finished_spans.find { |span| span.name == "host_tool_work" }

      expect(tool_span.parent_span_id).must_equal agent.span_id
      expect(host.parent_span_id).must_equal tool_span.span_id
      expect([tool_span.trace_id, host.trace_id].uniq).must_equal [agent.trace_id]
    end

    it "parents the execute_tool span to the invoke_agent span" do
      agent = agent_class_with_tools.new
      agent.provider.stub_response("", tool_calls: [{ name: "integration_tool", arguments: "{}" }])
      agent.provider.stub_response("Done!")
      agent.generate("Call the tool")

      run_span = @exporter.finished_spans.find { |span| span.name.start_with?("invoke_agent") }

      expect(tool_span.name).must_equal "execute_tool integration_tool"
      expect(tool_span.parent_span_id).must_equal run_span.span_id
    end
  end
end

describe Riffer::Tools::Runtime::Inline do
  it "behaves identically to base" do
    runtime = Riffer::Tools::Runtime::Inline.new

    expect(runtime).must_be_kind_of Riffer::Tools::Runtime
  end

  it "executes tool calls sequentially" do
    weather_tool = stub_tool("WeatherTool") do
      description "Gets the weather"

      params do
        required :city, :string
      end

      def call(context:, city:)
        text("Weather in #{city}: 20 degrees")
      end
    end

    runtime = Riffer::Tools::Runtime::Inline.new
    tool_call = Riffer::Messages::Assistant::ToolCall.new(
      call_id: "cid_1", name: "weather_tool", arguments: '{"city":"Toronto"}',
    )

    results = runtime.execute([tool_call], tools: [weather_tool], context: nil)

    expect(results.length).must_equal 1
    expect(results[0][1].content).must_equal "Weather in Toronto: 20 degrees"
  end
end

describe Riffer::Tools::Runtime::Fibers do
  it "executes tool calls concurrently" do
    seen = []

    tracking_tool = stub_tool("TrackingTool") do
      description "Tracks fibers"

      define_method(:call) do |context:, **|
        seen << Fiber.current.object_id
        sleep 0.01
        text("done")
      end
    end

    runtime = Riffer::Tools::Runtime::Fibers.new
    tool_calls = Array.new(3) do |i|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: "cid_#{i}", name: "tracking_tool", arguments: "{}",
      )
    end

    results = runtime.execute(tool_calls, tools: [tracking_tool], context: nil)

    expect(results.length).must_equal 3
    expect(seen.uniq.length).must_equal 3
  end

  it "returns every tool result inside a running reactor" do
    slow_tool = stub_tool("SlowishTool") do
      description "Sleeps then responds"

      def call(context:, **)
        sleep 0.01
        text("done")
      end
    end

    runtime = Riffer::Tools::Runtime::Fibers.new
    tool_calls = Array.new(3) do |i|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: "cid_#{i}", name: "slowish_tool", arguments: "{}",
      )
    end

    Sync do
      results = runtime.execute(tool_calls, tools: [slow_tool], context: nil)

      expect(results.length).must_equal 3
      expect(results.map { |(_, response)| response.content }).must_equal %w[done done done]
    end
  end
end

describe Riffer::Tools::Runtime::Threaded do
  it "executes tool calls in parallel" do
    thread_ids = Mutex.new
    seen = []

    tracking_tool = stub_tool("TrackingTool") do
      description "Tracks threads"

      define_method(:call) do |context:, **|
        thread_ids.synchronize { seen << Thread.current.object_id }
        sleep 0.01
        text("done")
      end
    end

    runtime = Riffer::Tools::Runtime::Threaded.new(max_concurrency: 3)
    tool_calls = Array.new(3) do |i|
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: "cid_#{i}", name: "tracking_tool", arguments: "{}",
      )
    end

    results = runtime.execute(tool_calls, tools: [tracking_tool], context: nil)

    expect(results.length).must_equal 3
    expect(seen.uniq.length).must_equal 3
  end
end
