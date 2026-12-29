# frozen_string_literal: true

require_relative 'lib/facturear/version'

Gem::Specification.new do |spec|
  spec.name = 'facturear'
  spec.version = Facturear::VERSION
  spec.authors = ['facture.ar']
  spec.summary = 'SDK de facture.ar: facturas electrónicas de ARCA (ex AFIP) con CAE desde Ruby.'
  spec.homepage = 'https://www.facture.ar/developers'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 2.3'
  spec.files = Dir.chdir(__dir__) { Dir['lib/**/*.rb', 'README.md', 'LICENSE'] }
  spec.metadata = {
    'homepage_uri' => spec.homepage,
    'source_code_uri' => 'https://github.com/facturear/facturear-ruby',
    'bug_tracker_uri' => 'https://github.com/facturear/facturear-ruby/issues',
    'documentation_uri' => 'https://docs.facture.ar',
    'rubygems_mfa_required' => 'true'
  }
end
