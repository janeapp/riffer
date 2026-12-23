# frozen_string_literal: true
# rbs_inline: enabled

# @rbs module-self Riffer::Providers::Base
module Riffer::Providers::GoogleCloud::Settings
  # @rbs @constructor_settings: Hash[Symbol, untyped]?

  #--
  # @rbs project_id: String?
  # @rbs location: String?
  # @rbs credentials: untyped
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(project_id: nil, location: nil, credentials: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = {
      **string_settings(project_id: project_id, location: location),
      credentials: credentials,
    }.compact
  end

  private

  #--
  # @rbs return: Riffer::Config::GoogleCloud
  def config_section
    Riffer.config.google_cloud
  end

  #--
  # @rbs return: Riffer::Providers::GoogleCloud::Client
  def build_client
    Riffer::Providers::GoogleCloud::Client.from_config(config_section, **constructor_settings)
  end
end
