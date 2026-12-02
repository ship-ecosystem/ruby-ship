#!/usr/bin/env ruby
require "uri"

# Rails merges DATABASE_URL into database.yml. Keep credentials out of Compose URLs.
if ENV["RAILS_ENV"] && (ENV["DATABASE_URL"].nil? || ENV["DATABASE_URL"].empty?) && ENV["DB_HOST"]
  scheme = { "postgres" => "postgresql", "mysql" => "mysql2", "mariadb" => "mysql2", "sqlserver" => "sqlserver" }[ENV["SHIP_DATABASE"]]
  if scheme
    user, password, database = %w[DB_USERNAME DB_PASSWORD DB_DATABASE].map { |name| URI.encode_uri_component(ENV.fetch(name)) }
    ENV["DATABASE_URL"] = "#{scheme}://#{user}:#{password}@#{ENV.fetch('DB_HOST')}:#{ENV.fetch('DB_PORT')}/#{database}"
  end
end

exec(*ARGV)
