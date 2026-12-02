#!/usr/bin/env ruby
require "uri"

# Rails merges DATABASE_URL into database.yml. Keep credentials out of Compose URLs.
if ENV["RAILS_ENV"] && ENV["DATABASE_URL"].to_s.empty?
  if ENV["SHIP_DATABASE"] == "sqlite" && ENV["RAILS_ENV"] == "production"
    ENV["DATABASE_URL"] = "sqlite3:#{ENV.fetch('SHIP_SQLITE_PATH')}"
  elsif ENV["DB_HOST"]
    scheme = { "postgres" => "postgresql", "mysql" => "mysql2", "mariadb" => "mysql2", "sqlserver" => "sqlserver" }[ENV["SHIP_DATABASE"]]
    if scheme
      database = ENV.fetch("DB_DATABASE")
      database = ENV.fetch("DB_TEST_DATABASE", "#{database}_test") if ENV["RAILS_ENV"] == "test"
      user, password, name = [ENV.fetch("DB_USERNAME"), ENV.fetch("DB_PASSWORD"), database].map { |value| URI.encode_uri_component(value) }
      ENV["DATABASE_URL"] = "#{scheme}://#{user}:#{password}@#{ENV.fetch('DB_HOST')}:#{ENV.fetch('DB_PORT')}/#{name}"
    end
  end
end

exec(*ARGV)
