# frozen_string_literal: true

require "test_helper"

describe "Riffer::Evals::VERSION" do
  it "matches the riffer version" do
    expect(Riffer::Evals::VERSION).must_equal Riffer::VERSION
  end
end
