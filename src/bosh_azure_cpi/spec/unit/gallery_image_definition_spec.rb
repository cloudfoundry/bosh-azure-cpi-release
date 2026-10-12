# frozen_string_literal: true

require 'spec_helper'

describe Bosh::AzureCloud::GalleryImageDefinition do
  let(:noble_metadata) do
    {
      'name' => 'bosh-azure-hyperv-ubuntu-noble',
      'os_type' => 'linux',
      'architecture' => 'x86_64',
      'generation' => 'gen2',
      'security_type' => 'TrustedLaunchSupported'
    }
  end

  def definition_for(overrides = {})
    described_class.new(noble_metadata.merge(overrides))
  end

  it 'derives name, identifier, and properties from stemcell metadata' do
    definition = definition_for

    expect(definition.name).to eq('bosh-azure-hyperv-ubuntu-noble-gen2-x64-tls')
    expect(definition.identifier).to eq(
      'publisher' => 'bosh',
      'offer' => 'bosh-azure-hyperv-ubuntu-noble',
      'sku' => 'gen2-x64-tls'
    )
    expect(definition.properties).to eq(
      'osType' => 'Linux',
      'hyperVGeneration' => 'V2',
      'architecture' => 'x64',
      'features' => [{ 'name' => 'SecurityType', 'value' => 'TrustedLaunchSupported' }]
    )
  end

  describe 'separating incompatible stemcells' do
    it 'assigns distinct names and identifiers for x64 and arm64 stemcells' do
      x64 = definition_for('architecture' => 'x86_64')
      arm64 = definition_for('architecture' => 'arm64')

      expect(arm64.name).not_to eq(x64.name)
      expect(arm64.identifier).not_to eq(x64.identifier)
    end

    it 'assigns distinct names and identifiers for gen1 and gen2 stemcells' do
      gen1 = definition_for('generation' => 'gen1')
      gen2 = definition_for('generation' => 'gen2')

      expect(gen1.name).not_to eq(gen2.name)
      expect(gen1.identifier).not_to eq(gen2.identifier)
    end

    it 'assigns distinct names and identifiers within Azure limits for every supported security type' do
      long_series = 'bosh-azure-hyperv-ubuntu-noble-fips-go_agent'
      security_types = [
        nil,
        'Standard',
        'TrustedLaunch',
        'TrustedLaunchSupported',
        'ConfidentialVM',
        'ConfidentialVMSupported',
        'TrustedLaunchAndConfidentialVmSupported'
      ]

      definitions = security_types.map do |security_type|
        metadata = noble_metadata.merge('name' => long_series)
        security_type.nil? ? metadata.delete('security_type') : metadata['security_type'] = security_type
        described_class.new(metadata)
      end

      names = definitions.map(&:name)
      identifiers = definitions.map(&:identifier)

      expect(names.uniq.size).to eq(security_types.size)
      expect(identifiers.uniq.size).to eq(security_types.size)
      expect(names).to all(have_attributes(length: be <= 80))
      expect(identifiers).to all(include(
        'offer' => have_attributes(length: be <= 64),
        'sku' => have_attributes(length: be <= 64)
      ))
    end

    it 'does not collide with legacy CPI image definitions' do
      series = 'bosh-azure-hyperv-ubuntu-jammy-go_agent'
      gen1 = described_class.new('name' => series, 'os_type' => 'linux', 'generation' => 'gen1')
      gen2 = described_class.new('name' => series, 'os_type' => 'linux', 'generation' => 'gen2')

      expect(gen1.name).not_to eq(series)
      expect(gen1.identifier).not_to eq('publisher' => 'bosh', 'offer' => series, 'sku' => 'gen1')
      expect(gen2.name).not_to eq("#{series}-gen2")
      expect(gen2.identifier).not_to eq('publisher' => 'bosh', 'offer' => "#{series}-gen2", 'sku' => 'gen2')
    end
  end

  describe 'normalizing equivalent stemcell metadata' do
    it 'treats omitted generation and architecture as gen1 x64' do
      minimal = described_class.new('name' => 'bosh-azure-hyperv-ubuntu-jammy-go_agent', 'os_type' => 'linux')
      explicit = described_class.new(
        'name' => 'bosh-azure-hyperv-ubuntu-jammy-go_agent',
        'os_type' => 'linux',
        'generation' => 'gen1',
        'architecture' => 'x86_64'
      )

      expect(minimal.name).to eq(explicit.name)
      expect(minimal.identifier).to eq(explicit.identifier)
      expect(minimal.properties).to eq(explicit.properties)
    end

    it 'maps architecture aliases to the same definition' do
      expect(definition_for('architecture' => 'x86_64').name).to eq(definition_for('architecture' => 'x64').name)
      expect(definition_for('architecture' => 'arm64').name).to eq(definition_for('architecture' => 'aarch64').name)
      expect(definition_for('architecture' => 'arm64').identifier).to eq(definition_for('architecture' => 'ARM64').identifier)
    end

    it 'matches security_type case-insensitively' do
      canonical = definition_for('security_type' => 'TrustedLaunchSupported')
      lowercase = definition_for('security_type' => 'trustedlaunchsupported')

      expect(lowercase.name).to eq(canonical.name)
      expect(lowercase.identifier).to eq(canonical.identifier)
    end

    it 'ignores security_type for gen1 stemcells' do
      gen1_with_security = definition_for('generation' => 'gen1', 'security_type' => 'TrustedLaunchSupported')
      gen1_without_security = described_class.new(noble_metadata.except('security_type').merge('generation' => 'gen1'))

      expect(gen1_with_security.name).to eq(gen1_without_security.name)
      expect(gen1_with_security.identifier).to eq(gen1_without_security.identifier)
      expect(gen1_with_security.properties).to eq(gen1_without_security.properties)
      expect(gen1_with_security.properties).not_to have_key('features')
    end
  end

  describe 'validation' do
    it 'rejects stemcells without a name' do
      definition = described_class.new(noble_metadata.except('name'))

      expect { definition.name }.to raise_error(Bosh::Clouds::CloudError, /Could not find stemcell name/)
      expect { definition.identifier }.to raise_error(Bosh::Clouds::CloudError, /Could not find stemcell name/)
    end

    it 'rejects unsupported security types on gen2 stemcells' do
      definition = definition_for('security_type' => 'Unknown')

      expect { definition.name }.to raise_error(Bosh::Clouds::CloudError, /Unsupported security_type 'Unknown'/)
      expect { definition.identifier }.to raise_error(Bosh::Clouds::CloudError, /Unsupported security_type 'Unknown'/)
    end

    it 'rejects invalid os_type' do
      definition = definition_for('os_type' => 'macos')

      expect { definition.properties }.to raise_error(Bosh::Clouds::CloudError, /Invalid os_type 'macos'/)
    end
  end
end
