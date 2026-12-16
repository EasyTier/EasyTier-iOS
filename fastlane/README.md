fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

### sync_metadata

```sh
[bundle exec] fastlane sync_metadata
```

Sync App Store metadata for both iOS and macOS

### release_all

```sh
[bundle exec] fastlane release_all
```

Build and upload both iOS and macOS releases to App Store Connect

----


## iOS

### ios release

```sh
[bundle exec] fastlane ios release
```

Push a new iOS release build to the App Store

----


## Mac

### mac release

```sh
[bundle exec] fastlane mac release
```

Push a new macOS release build to the App Store

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
