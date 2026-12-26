# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# base64 is a bundled gem on Ruby 3.4+ and is not part of every
# consumer bundle; the signature lane must not depend on it (#802). A
# load-path blocker stands in for the missing gem in a subprocess.
RSpec.describe "XML Signature without the base64 gem" do
  let(:sign_and_verify) do
    <<~RUBY
      require "moxml"
      require "moxml/signature"
      abort "base64 loaded" if defined?(Base64)

      ctx = Moxml.new(:nokogiri)
      key = OpenSSL::PKey::RSA.generate(2048)
      doc = ctx.parse("<doc><greeting>Hello, World!</greeting></doc>")
      signature = Moxml::Signature.sign(
        document: doc, key: key, context: ctx,
        signature_method: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
        canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
        digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
        reference_uri: "",
        transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
      )
      serialized = Moxml::Signature::Serializer.new(context: ctx).serialize(signature)
      doc.root.add_child(serialized.root)
      result = Moxml::Signature.verify(context: ctx, document: doc, key: key)
      abort "signature invalid" unless result.valid?
      puts "SIGNATURE_OK"
    RUBY
  end

  it "signs and verifies with base64 blocked on the load path" do
    out = Dir.mktmpdir do |dir|
      File.write(File.join(dir, "base64.rb"),
                 'raise LoadError, "simulated bundle without base64"')
      IO.popen(
        [RbConfig.ruby, "-I", dir, "-e", sign_and_verify],
        err: %i[child out],
        "RUBYOPT" => "-rbundler/setup",
        &:read
      )
    end

    expect(out).to include("SIGNATURE_OK"), "subprocess output:\n#{out}"
  end
end
