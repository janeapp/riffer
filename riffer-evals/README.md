# Riffer Evals

LLM-as-judge evals for [Riffer](https://riffer.ai) agents: evaluators, scenarios, and a runner that scores an agent's outputs.

## Installation

Add to your application's Gemfile:

```ruby
gem "riffer-evals"
```

Without Bundler's auto-require, load it with `require "riffer/evals"`.

## Versioning

riffer-evals shares riffer's major and minor version, and works with any riffer release in the same minor (riffer-evals X.Y.Z needs riffer `~> X.Y.0`). When upgrading riffer to a new minor, upgrade riffer-evals with it.

## Documentation

The [Evals guide](https://riffer.ai/guides/evals/) covers configuration, evaluators and the runner. The source, issue tracker and contributing guide are at [github.com/janeapp/riffer](https://github.com/janeapp/riffer).

## License

Licensed under the MIT License. See `LICENSE.txt` for details.
