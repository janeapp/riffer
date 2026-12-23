# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::DeferredToolGateway do
  let(:gateway) { Riffer::Providers::DeferredToolGateway }
  let(:gateway_name) { Riffer::Providers::DeferredToolGateway::Tool.name }

  let(:list_events) do
    stub_tool("ListEvents") do
      identifier "calendar/list_events"
      description "Lists calendar events"
      params { required :date, :string, description: "The date, as YYYY-MM-DD" }
    end
  end

  let(:create_event) { stub_tool("CreateEvent") { description "Creates a calendar event" } }
  let(:deferred) { [list_events, create_event] }

  def tool_call(name, id, arguments = "{}")
    Riffer::Messages::Assistant::ToolCall.new(call_id: id, name: name, arguments: arguments)
  end

  def gateway_call(id, arguments)
    tool_call(gateway_name, id, arguments)
  end

  def result(id, name, content: "", loaded: [], error: nil, error_type: nil)
    Riffer::Messages::Tool.new(
      content,
      tool_call_id: id,
      name: name,
      loaded_tools: loaded.map { |tool| Riffer::Messages::Tool::LoadedTool.from_tool(tool) },
      error: error,
      error_type: error_type,
    )
  end

  def refused(id, name)
    result(id, name, error: "Tool '#{name}' has not been loaded", error_type: :tool_not_loaded)
  end

  def calls(*tool_calls)
    Riffer::Messages::Assistant.new("", tool_calls: tool_calls)
  end

  def loading(id = "c_1", tools = [list_events, create_event])
    [calls(tool_call("connect_calendar", id)), result(id, "connect_calendar", loaded: tools)]
  end

  def wire(messages)
    gateway.wrap_messages(messages).map(&:to_h)
  end

  describe "Tool" do
    let(:tool) { Riffer::Providers::DeferredToolGateway::Tool }
    let(:schema) do
      {
        type: "object",
        properties: {
          "name" => { type: "string",
                      description: "The loaded tool's exact name, copied from the result that loaded it", },
          "arguments" => {
            type: "string",
            description: "The loaded tool's arguments as a JSON-encoded object string matching its parameters, such " \
                         "as \"{\\\"query\\\":\\\"red shoes\\\",\\\"limit\\\":5}\". Numbers and booleans stay " \
                         "unquoted inside it. Use \"{}\" for a tool without parameters.",
          },
        },
        required: %w[name arguments],
        additionalProperties: false,
      }
    end

    it "is a valid tool named riffer_gateway" do
      expect([tool.name, tool.validate_as_tool!]).must_equal ["riffer_gateway", true]
    end

    it "takes a string name and string arguments, both required, with no other properties" do
      expect(tool.parameters_schema).must_equal schema
    end

    it "has the same schema in strict mode, with no free-form object" do
      expect(tool.parameters_schema(strict: true)).must_equal schema
    end
  end

  describe ".wrap_messages" do
    it "re-encodes a call to a loaded tool as a gateway call with the same id" do
      assistant = Riffer::Messages::Assistant.new(
        "Checking",
        id: "msg_1",
        tool_calls: [tool_call("calendar/list_events", "c_2", '{"date":"2026-11-06"}'),
                     tool_call("get_weather", "c_3"),],
      )

      wrapped = gateway.wrap_messages([*loading, assistant]).last

      expect(wrapped.id).must_equal "msg_1"
      expect(wrapped.content).must_equal "Checking"
      expect(wrapped.tool_calls).must_equal [
        gateway_call("c_2", '{"name":"calendar/list_events","arguments":"{\"date\":\"2026-11-06\"}"}'),
        tool_call("get_weather", "c_3"),
      ]
    end

    it "keeps provider_metadata on a re-encoded assistant message" do
      assistant = Riffer::Messages::Assistant.new(
        tool_calls: [tool_call("calendar/list_events", "c_2")],
        provider_metadata: { "upstream" => "us-east-1" },
      )

      wrapped = gateway.wrap_messages([*loading, assistant]).last

      expect(wrapped.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "renames a gateway call's result to the gateway and keeps its tool_call_id and content" do
      messages = [*loading, calls(tool_call("calendar/list_events", "c_2")),
                  result("c_2", "calendar/list_events", content: "3 events"),]

      wrapped = gateway.wrap_messages(messages).last

      expect([wrapped.tool_call_id, wrapped.name, wrapped.content]).must_equal ["c_2", gateway_name, "3 events"]
    end

    it "leaves a call made before its tool loaded as it is, with its result" do
      direct = [calls(tool_call("calendar/list_events", "c_0")), result("c_0", "calendar/list_events")]

      expect(wire([*direct, *loading]).take(2)).must_equal direct.map(&:to_h)
    end

    it "leaves a call as it is when the only result that loaded its tool was an error" do
      messages = [
        calls(tool_call("connect_calendar", "c_1")),
        result("c_1", "connect_calendar", loaded: [list_events], error: "Calendar is down"),
        calls(tool_call("calendar/list_events", "c_2")),
        result("c_2", "calendar/list_events", content: "3 events"),
      ]

      expect(wire(messages)).must_equal messages.map(&:to_h)
    end

    it "sends a call refused as not loaded, and its result, through the gateway" do
      messages = [
        calls(tool_call("connect_calendar", "c_1"), tool_call("calendar/list_events", "c_2")),
        refused("c_2", "calendar/list_events"),
      ]

      sent = gateway.wrap_messages(messages)

      expect(sent.first.tool_calls.map(&:name)).must_equal ["connect_calendar", gateway_name]
      expect(sent.last.name).must_equal gateway_name
    end

    it "appends each loaded tool's name, description and parameters to the result that loaded it" do
      wrapped = gateway.wrap_messages(loading).last

      expect(wrapped.name).must_equal "connect_calendar"
      expect(wrapped.content).must_equal <<~TEXT.chomp
        These tools are now loaded. They are not in your tool list, so calling one by its own name fails. Call each one through the riffer_gateway tool: set name to the tool's name exactly as written below, and set arguments to a string holding its arguments as a JSON object that matches its parameters. Use "{}" as arguments for a tool without parameters.

        [{"name":"calendar/list_events","description":"Lists calendar events","parameters":{"type":"object","properties":{"date":{"type":"string","description":"The date, as YYYY-MM-DD"}},"required":["date"],"additionalProperties":false}},{"name":"create_event","description":"Creates a calendar event","parameters":{"type":"object","properties":{},"required":[],"additionalProperties":false}}]
      TEXT
    end

    it "replays a load's snapshot after a loaded tool's description and parameters change" do
      messages = loading
      before = wire(messages)
      list_events.description "Lists calendar events, newest first"
      list_events.params { required :day, :string }

      expect(wire(messages)).must_equal before
    end

    it "keeps a loading result's own content ahead of the description" do
      loaded = result("c_1", "connect_calendar", content: "Connected.", loaded: [create_event])

      content = gateway.wrap_messages([loaded]).first.content

      expect(content).must_match(/\AConnected\.\n\nThese tools are now loaded\./)
    end

    it "describes nothing for an error result" do
      messages = [result("c_1", "connect_calendar", loaded: [list_events], error: "Calendar is down")]

      expect(gateway.wrap_messages(messages)).must_equal messages
    end

    it "returns the same bytes on every call" do
      messages = [
        Riffer::Messages::User.new("What's on?"),
        *loading,
        calls(tool_call("calendar/list_events", "c_2", '{"date":"x"}')),
        result("c_2", "calendar/list_events", content: "3 events"),
      ]

      expect(wire(messages)).must_equal wire(messages)
    end

    it "leaves the messages it is given untouched" do
      messages = [*loading, calls(tool_call("create_event", "c_2"))]
      before = messages.map(&:to_h)

      gateway.wrap_messages(messages)

      expect(messages.map(&:to_h)).must_equal before
    end

    it "returns the messages as they are without a load or a refused call" do
      messages = [calls(tool_call("create_event", "c_1")), result("c_1", "create_event")]

      expect(gateway.wrap_messages(messages)).must_equal messages
    end
  end

  describe ".used_in?" do
    it "is true for a history with a load or a call refused as not loaded" do
      expect([loading, [refused("c_1", "create_event")]].map { |messages| gateway.used_in?(messages) }).
        must_equal [true, true]
    end

    it "is false for a history with neither" do
      messages = [
        calls(tool_call("connect_calendar", "c_1")),
        result("c_1", "connect_calendar", loaded: [list_events], error: "Calendar is down"),
        result("c_2", "get_weather", content: "Sunny"),
      ]

      expect(gateway.used_in?(messages)).must_equal false
    end
  end

  describe ".unwrap_tool_call" do
    it "turns a gateway call into a call to the named tool with its arguments as given" do
      call = gateway_call("c_1", '{"name":"calendar/list_events","arguments":"{\"date\": \"2026-11-06\"}"}')

      expect(gateway.unwrap_tool_call(call, deferred)).
        must_equal tool_call("calendar/list_events", "c_1", '{"date": "2026-11-06"}')
    end

    it "decodes a tool's wire name" do
      call = gateway_call("c_1", '{"name":"calendar__list_events","arguments":"{}"}')

      expect(gateway.unwrap_tool_call(call, deferred).name).must_equal "calendar/list_events"
    end

    it "round-trips a call wrapped by wrap_messages" do
      original = tool_call("calendar/list_events", "c_2", '{"date":"2026-11-06"}')
      wrapped = gateway.wrap_messages([*loading, calls(original)])

      expect(gateway.unwrap_tool_call(wrapped.last.tool_calls.first, deferred)).must_equal original
    end

    it "decodes a direct call to a deferred tool" do
      call = tool_call("calendar__list_events", "c_1", '{"date":"x"}')

      expect(gateway.unwrap_tool_call(call, deferred)).
        must_equal tool_call("calendar/list_events", "c_1", '{"date":"x"}')
    end

    it "leaves a call to any other tool alone" do
      call = tool_call("get_weather", "c_1")

      expect(gateway.unwrap_tool_call(call, deferred)).must_be_same_as call
    end

    [
      "not json",
      "",
      "[]",
      '{"name":"create_event"}',
      '{"name":"create_event","arguments":{"date":"x"}}',
      '{"name":42,"arguments":"{}"}',
      '{"name":"missing","arguments":"{"}',
      '{"name":"get_weather","arguments":"{}"}',
    ].each do |arguments|
      it "leaves a gateway call with arguments #{arguments.inspect} as a gateway call" do
        call = gateway_call("c_1", arguments)

        expect(gateway.unwrap_tool_call(call, deferred)).must_be_same_as call
      end
    end
  end

  describe ".unwrap_parts" do
    it "unwraps gateway calls and keeps every other part in order" do
      parts = [
        Riffer::Messages::Assistant::TextPart.new("Sure"),
        gateway_call("c_1", '{"name":"create_event","arguments":"{}"}'),
        tool_call("get_weather", "c_2"),
      ]

      expect(gateway.unwrap_parts(parts, deferred)).must_equal [parts[0], tool_call("create_event", "c_1"), parts[2]]
    end

    it "returns the parts unchanged without a deferred tool to carry" do
      parts = [gateway_call("c_1", '{"name":"create_event","arguments":"{}"}')]

      expect(gateway.unwrap_parts(parts, [])).must_be_same_as parts
    end
  end

  describe "Sink" do
    let(:events) { [] }
    let(:sink) { gateway.unwrapping_sink(events, deferred) }

    def delta(id, name, fragment)
      Riffer::StreamEvents::ToolCallDelta.new(item_id: id, name: name, arguments_delta: fragment)
    end

    def done(id, name, arguments)
      Riffer::StreamEvents::ToolCallDone.new(item_id: id, call_id: id, name: name, arguments: arguments)
    end

    it "drops a gateway call's deltas, including ones that don't repeat its name" do
      sink << delta("c_1", gateway_name, '{"name":')
      sink << delta("c_1", nil, '"create_event"}')
      sink << delta("c_2", "get_weather", "{}")

      expect(events.map(&:to_h)).must_equal [delta("c_2", "get_weather", "{}").to_h]
    end

    it "unwraps a finished gateway call" do
      sink << done("c_1", gateway_name, '{"name":"calendar__list_events","arguments":"{\"date\":\"x\"}"}')

      expect(events.map(&:to_h)).must_equal [done("c_1", "calendar/list_events", '{"date":"x"}').to_h]
    end

    it "decodes a direct call to a deferred tool" do
      sink << delta("c_1", "calendar__list_events", '{"date":')
      sink << delta("c_1", nil, '"x"}')
      sink << done("c_1", "calendar__list_events", '{"date":"x"}')

      expect(events.map(&:to_h)).must_equal [
        delta("c_1", "calendar/list_events", '{"date":').to_h,
        delta("c_1", nil, '"x"}').to_h,
        done("c_1", "calendar/list_events", '{"date":"x"}').to_h,
      ]
    end

    it "passes on a malformed gateway call and every other event as they are" do
      malformed = done("c_1", gateway_name, "{}")
      text = Riffer::StreamEvents::TextDelta.new("Hi")
      sink << malformed
      sink << text

      expect(events).must_equal [malformed, text]
    end

    it "is the sink itself without a deferred tool to carry" do
      expect(gateway.unwrapping_sink(events, [])).must_be_same_as events
    end
  end
end
