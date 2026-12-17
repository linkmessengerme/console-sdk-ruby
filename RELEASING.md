# Releasing

Use `Link Messenger <dev@linkmessenger.me>` for Git authors, committers and
taggers. Publish through the Link Messenger RubyGems account (MFA required; the
gemspec sets `rubygems_mfa_required`). Review source, history and the built gem
for personal names, paths and credentials.

1. Update `LinkConsole::VERSION` in `lib/link_console_sdk/version.rb` and date
   the changelog.
2. Run the release checks on a supported Ruby:

```sh
bundle config set --local path vendor/bundle
bundle install
bundle exec rake test
bundle exec rake rubocop
gem build link_console_sdk.gemspec   # must print no warnings
gem spec link_console_sdk-*.gem files # review the packaged file list
```

3. Install the built gem in a clean consumer environment and verify its API:

```sh
mkdir -p /tmp/link-sdk-consumer && cd /tmp/link-sdk-consumer
gem install --install-dir ./gems /path/to/link_console_sdk-X.Y.Z.gem
GEM_HOME=./gems GEM_PATH=./gems ruby -e 'require "link_console_sdk"; puts LinkConsole::VERSION'
```

4. Commit the reviewed changes on a release branch and publish them to `main`.
   Create an annotated tag `vX.Y.Z` (`git tag -a vX.Y.Z -m "vX.Y.Z"`) on the
   release commit and push it. Existing tags are never moved.
5. Push the reviewed gem with `gem push link_console_sdk-X.Y.Z.gem`. Use a
   scoped RubyGems API key of the Link Messenger account (push rights for this
   gem only), supplied through `GEM_HOST_API_KEY` in the publishing process, and
   enter the MFA code when prompted. Do not put credentials in source, shell
   history or repository files.
6. Verify the release page on rubygems.org and install the release from
   RubyGems in a clean environment.

Never overwrite or yank-and-reuse an existing version: a published version is
immutable. Fix problems with a new patch release.
