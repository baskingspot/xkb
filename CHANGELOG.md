# Changelog

All notable changes to xkb are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- `State` and the keysym conversions, moved from Framezero.

### Changed

- `State` no longer stores its allocator. Pass the one that `State.init` got to `State.deinit`.
