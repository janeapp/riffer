# frozen_string_literal: true
# rbs_inline: enabled

# Gemini models on Gemini Enterprise Agent Platform (formerly Vertex AI). The
# request and response bodies match the Gemini Developer API's, so this only
# swaps the transport, the resource paths and the structured output field.
class Riffer::Providers::GoogleCloud < Riffer::Providers::Gemini
  include Riffer::Providers::GoogleCloud::Settings

  # Agent Platform model ids may carry an +@version+ suffix.
  VALID_MODEL_PATTERN = /\A[a-zA-Z0-9._@-]+\z/ #: Regexp

  REASONING_FORMAT = "google-cloud-generate-content-v1" #: String

  # Agent Platform label keys and values: at most 63 characters of lowercase
  # letters, digits, underscores and dashes; keys start with a letter.
  LABEL_MAX_LENGTH = 63 #: Integer
  LABEL_INVALID_CHARACTERS = /[^\p{Ll}\p{Lo}\p{N}_-]/ #: Regexp

  #--
  # @rbs return: String
  def self.semconv_provider_name
    "gcp.vertex_ai"
  end

  private

  # Tags go out as request labels, merged over any +labels+ model option.
  #--
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs model: String?
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(messages, model, options)
    params = super(messages, model, options.except(:labels))
    labels = (options[:labels] || {}).transform_keys(&:to_s).merge(tag_labels(options[:tags] || {}))
    params[:labels] = labels unless labels.empty?
    params
  end

  # Rewrites tags into valid labels (downcased, invalid characters replaced by
  # an underscore, cut to 63 characters) and drops keys that don't start with
  # a letter, so a tag like agent: "support/triage_agent" can't fail the call.
  #--
  # @rbs tags: Hash[untyped, untyped]
  # @rbs return: Hash[String, String]
  def tag_labels(tags)
    labels = {} #: Hash[String, String]
    tags.each do |key, value|
      next if value.nil?

      label_key = to_label(key)
      labels[label_key] = to_label(value) if label_key.match?(/\A\p{L}/)
    end
    labels
  end

  #--
  # @rbs value: untyped
  # @rbs return: String
  def to_label(value)
    value.to_s.downcase.gsub(LABEL_INVALID_CHARACTERS, "_")[0, LABEL_MAX_LENGTH].to_s
  end

  #--
  # @rbs return: String
  def reasoning_format
    REASONING_FORMAT
  end

  # Agent Platform declares responseFormat as a repeated field.
  #--
  # @rbs json_schema: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def structured_output_config(json_schema)
    { responseFormat: [{ text: { mimeType: "APPLICATION_JSON", schema: json_schema } }] }
  end

  #--
  # @rbs model: String
  # @rbs method: String
  # @rbs return: String
  def api_path(model, method)
    validate_model!(model)
    "publishers/google/models/#{model}:#{method}"
  end

  #--
  # @rbs model: String
  # @rbs return: void
  def validate_model!(model)
    return if model.match?(VALID_MODEL_PATTERN)

    raise Riffer::ArgumentError,
          "Invalid model name: #{model.inspect}. Model must contain only alphanumeric characters, " \
          "hyphens, dots, underscores, and @."
  end
end
