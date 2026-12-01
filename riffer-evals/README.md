# Riffer Evals

LLM-as-judge evals for [Riffer](https://riffer.ai) agents: evaluators, scenarios, and a runner that scores an agent's outputs.

## Installation

Add to your application's Gemfile:

```ruby
gem "riffer-evals"
```

Without Bundler's auto-require, load it with `require "riffer/evals"`.

## Versioning

riffer-evals is released in lockstep with riffer, and each release shares riffer's version number. It requires a riffer release from the same minor, no older than itself (riffer-evals 0.61.1 needs riffer `~> 0.61.1`), so upgrade the two gems together.

## Documentation

The [Evals guide](https://riffer.ai/guides/evals/) covers configuration, evaluators and the runner. The source, issue tracker and contributing guide are at [github.com/janeapp/riffer](https://github.com/janeapp/riffer).

## License

Licensed under the MIT License. See `LICENSE.txt` for details.
