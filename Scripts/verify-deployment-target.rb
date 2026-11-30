#!/usr/bin/env ruby
# Compare semantic versions from the actual package model, XcodeGen spec and
# app plist. Invoked from lint and app packaging, without resolving packages.
require 'json'
require 'yaml'
require 'open3'

root = File.expand_path('..', __dir__)
spec_path = ARGV.fetch(0, File.join(root, 'project.yml'))
manifest, status = Open3.capture2('swift', 'package', '--package-path', root, 'dump-package')
abort 'error: cannot read SwiftPM deployment target' unless status.success?
platform = JSON.parse(manifest).fetch('platforms').find { |entry| entry['platformName'] == 'macos' }
spec = YAML.load_file(spec_path)
plist, status = Open3.capture2('/usr/bin/plutil', '-extract', 'LSMinimumSystemVersion', 'raw', File.join(root, 'Info.plist'))
abort 'error: cannot read Info.plist minimum system version' unless status.success?
versions = {
  'Package.swift' => platform.fetch('version'),
  'project.yml' => spec.fetch('options').fetch('deploymentTarget').fetch('macOS'),
  'Info.plist' => plist.strip
}
normalized = versions.values.map do |version|
  abort 'error: invalid deployment target version' unless version.to_s.match?(/\A\d+(\.\d+){0,2}\z/)
  parts = version.to_s.split('.').map(&:to_i)
  parts + [0] * (3 - parts.length)
end
abort "error: deployment targets disagree: #{versions}" unless normalized.uniq.length == 1
puts "deployment targets agree: macOS #{versions.fetch('project.yml')}"
