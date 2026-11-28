# frozen_string_literal: true

# Sends every request of requests.tsv for the given mode to a running server and checks
# the OAI error code or the verb element of each response.
# usage: ruby test/apache/check.rb http://localhost:8080/oai uniform|column
require "net/http"
require "uri"

base, mode = ARGV
abort "usage: check.rb URL uniform|column" unless base && mode
uri = URI(base)
fails = 0
total = 0
File.readlines(File.join(__dir__, "requests.tsv"), chomp: true).each do |line|
  next if line.start_with?("#") || line.strip.empty?

  m, query, expected = line.split("\t", 3)
  next unless [mode, "both"].include?(m)

  total += 1
  u = uri.dup
  u.query = query.empty? ? nil : query
  res = Net::HTTP.get_response(u)
  body = res.body.to_s
  got = body[/<error code="([A-Za-z]+)"/, 1] || body[%r{</request>\s*<([A-Za-z]+)}, 1] || "HTTP #{res.code}"
  ctype = res["content-type"].to_s
  ok = got == expected && res.code == "200" && ctype.match?(/\Atext\/xml; charset=utf-8\z/i)
  got = "#{got} (#{ctype})" if got == expected && !ok
  fails += 1 unless ok
  puts format("%-4s %-9s %-24s %s", ok ? "ok" : "FAIL", got, expected, query.empty? ? "(empty)" : query)
end
puts "#{total - fails}/#{total} passed (#{mode})"
exit(fails.zero? ? 0 : 1)
