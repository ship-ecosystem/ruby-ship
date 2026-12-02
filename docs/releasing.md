# Releasing the Ruby Ship gem

A Ruby Ship gem release is distinct from the application bundles produced by
`ship release`. The gem version lives in `lib/ship/version.rb` and is read by
`ruby-ship.gemspec`. Git tags have a `v` prefix, for example `v0.1.1`.

1. Set the new version in `lib/ship/version.rb`. Run `ruby test/contract.rb`
   and `ruby test/terminal.rb`.
2. Build the gem and test it with a project-scoped install or a temporary gem
   directory. Check that `ship --version` matches the version in the gemspec.
3. Push the release commit to `main` and check Ruby Ship CI. It tests packaging
   on Ruby 3.3, 3.4, and 4.0, along with the Docker release and framework smoke
   tests.
4. Tag the tested commit and push the tag.

   ```sh
   ship_version=$(ruby -r ./lib/ship/version -e 'print Ship::VERSION')
   git tag -a "v$ship_version" -m "Ruby Ship $ship_version"
   git push origin "v$ship_version"
   ```

5. Build from the tagged source and publish with a RubyGems account authorized
   to push `ruby-ship`. Publishing uses a manual `gem push`.
   [RubyGems publishing guide](https://guides.rubygems.org/publishing/)

   ```sh
   gem build ruby-ship.gemspec
   gem push "ruby-ship-$ship_version.gem"
   ```

6. Check the version on RubyGems, then install it in a project bundle and run
   `bundle exec ship --version`. Use a new version for a follow-up release.
   [Ruby Ship on RubyGems](https://rubygems.org/gems/ruby-ship)
