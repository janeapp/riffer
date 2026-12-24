# Changelog

## [0.72.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.71.0...riffer-evals/v0.72.0) (2026-12-24)


### Features

* **providers:** add TokenUsage.sum ([#742](https://github.com/janeapp/riffer/issues/742)) ([725d157](https://github.com/janeapp/riffer/commit/725d157a7410d779b6f2ac0fcf635fe879508fb9))

## [0.71.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.70.0...riffer-evals/v0.71.0) (2026-12-24)


### Features

* **evals:** set a provider for the judge ([#722](https://github.com/janeapp/riffer/issues/722)) ([554d80a](https://github.com/janeapp/riffer/commit/554d80aa4c81819365a5cb64e0f4f56ba7bd05e6)), refs [#698](https://github.com/janeapp/riffer/issues/698)

## [0.70.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.69.0...riffer-evals/v0.70.0) (2026-12-23)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.69.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.68.0...riffer-evals/v0.69.0) (2026-12-22)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.68.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.67.0...riffer-evals/v0.68.0) (2026-12-18)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.67.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.66.0...riffer-evals/v0.67.0) (2026-12-15)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.66.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.65.0...riffer-evals/v0.66.0) (2026-12-14)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.65.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.64.0...riffer-evals/v0.65.0) (2026-12-09)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.64.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.63.0...riffer-evals/v0.64.0) (2026-12-08)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.63.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.62.1...riffer-evals/v0.63.0) (2026-12-08)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.62.1](https://github.com/janeapp/riffer/compare/riffer-evals/v0.62.0...riffer-evals/v0.62.1) (2026-12-04)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.62.0](https://github.com/janeapp/riffer/compare/riffer-evals/v0.61.1...riffer-evals/v0.62.0) (2026-12-01)


### Miscellaneous Chores

* **riffer-evals:** Synchronize riffer versions

## [0.61.1](https://github.com/janeapp/riffer/compare/riffer-evals/v0.61.0...riffer-evals/v0.61.1) (2026-12-01)


### Bug Fixes

* **evals:** accept any riffer patch release in the same minor ([#635](https://github.com/janeapp/riffer/issues/635)) ([3c68784](https://github.com/janeapp/riffer/commit/3c687849f0da8c95440519b7a2f602dd18d6335c))

## [0.61.0](https://github.com/janeapp/riffer/compare/riffer-evals-v0.60.0...riffer-evals/v0.61.0) (2026-12-01)


### ⚠ BREAKING CHANGES

* **evals:** `Riffer::Evals`, `Riffer::Config::Evals` and `config.evals` are removed from riffer. Add the `riffer-evals` gem, which keeps the `Riffer::Evals` API, require it (`require "riffer/evals"` without Bundler's auto-require), and move `config.evals.judge_model` to `Riffer::Evals.config.judge_model` (see UPGRADING.md).

### Features

* **evals:** move evals out of core into the riffer-evals gem ([#632](https://github.com/janeapp/riffer/issues/632)) ([79a4adf](https://github.com/janeapp/riffer/commit/79a4adfd26cf32bfc0cf365c19a6f7ba81f5b30f))

## Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
