require_relative "lib/ship/version"

Gem::Specification.new do |spec|
  spec.name = "ruby-ship"
  spec.version = Ship::VERSION
  spec.summary = "Docker development environments and portable releases for Ruby apps"
  spec.authors = ["Ship Ecosystem contributors"]
  spec.homepage = "https://github.com/ship-ecosystem/ruby-ship"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir["lib/**/*.rb", "exe/*", "schema/*.json", "templates/**/*", "README.md", "LICENSE.md", "docs/**/*.md"]
  spec.bindir = "exe"
  spec.executables = ["ship"]
  spec.require_paths = ["lib"]
end
