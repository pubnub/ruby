# frozen_string_literal: true
# encoding: utf-8

require 'helpers/spec_helper'

describe Pubnub::Crypto::AesGcmCryptor do
  # Shared PNED payloads. Metadata is the nonce; the tag follows the ciphertext.
  VECTORS = [
    {
      name: 'hello',
      cipher_key: 'enigma',
      plaintext: 'Hello world',
      payload_hex: '504e4544014143474d0c0102030405060708090a0b0cea1b5780788b593294f898dabd1d02d7219c77218ad262c4a9aecc'
    },
    {
      name: 'unicode',
      cipher_key: 'enigma',
      plaintext: 'héllo 你好',
      payload_hex: '504e4544014143474d0c111111111111111111111111d138fbfc4bd0c337e29d9f2c98a5dd072360f4433e2979f440fc7827b3'
    },
    {
      name: 'binary',
      cipher_key: 'myCipherKey',
      plaintext: [0x00, 0xff, 0x7f, 0x80].pack('C*'),
      payload_hex: '504e4544014143474d0c000102030405060708090a0bc411f0f18fefca7becf7235b4d09b970d4d56d19'
    },
    {
      name: 'json-emoji',
      cipher_key: 'enigma',
      plaintext: '{"text":"Hello, 世界! 🌍","n":42}',
      payload_hex: '504e4544014143474d0cffffffffffffffffffffffff0d54b73ce2509d4e7655043f5b103cb4f1e78738a73a2f56109813955359b4784774de1954f835d4d739805631c5cdcc3467607259',
      json: true
    },
    {
      name: 'one-block',
      cipher_key: 'enigma',
      plaintext: '0123456789abcdef',
      payload_hex: '504e4544014143474d0c8f5a2d1b6e9c4ef0a37d83b9fd24a488008bd084305aaee605b349028c21b92d48f4dd5c71e99dce881c2ec9'
    },
    {
      name: 'multi-block-json',
      cipher_key: 'enigma',
      plaintext: '{"text":"Hello, 世界! 🌍","n":42,"list":[1,2,3],"nested":{"ok":true}}',
      payload_hex: '504e4544014143474d0cffffffffffffffffffffffff0d54b73ce2509d4e7655043f5b103cb4f1e78738a73a2f56109813955359b4784774de19050b4f14f7a439a859ac6c327856fe1af874bbe888945c603004176ddab22578e407663346d307669e83fa4c9a8b13743a07a21b7f',
      json: true
    },
    {
      name: 'unicode-key-multiblock',
      cipher_key: 'ключ 🔑 key',
      plaintext: "Line one\n\tLine two with \"quotes\" & symbols <>/\\ — spans several AES blocks.",
      payload_hex: '504e4544014143474d0c000000000000000000000000326052d9ff1b757ed8810f5d6f87a7c021920eb09b82e47049efecf5094f6f5837691e9fb66539dfc47d434cc01b783527c4d62ae2d8163043f86dc7ac405b90971ceaa07134add2be50dfd60f8390572d9b05255f3097614e888fcca4'
    },
    {
      name: 'single-byte',
      cipher_key: 'customKey',
      plaintext: 'a',
      payload_hex: '504e4544014143474d0ca1a2a3a4a5a6a7a8a9aaabacfbeef1ccce8f5a09087348786b99b75076'
    },
    {
      name: 'empty',
      cipher_key: 'enigma',
      plaintext: '',
      payload_hex: '504e4544014143474d0c090807060504030201000102d2cc905e1cc396312f67a8be4c17fb43'
    }
  ].freeze

  JSON_VECTORS = VECTORS.select { |vector| vector[:json] }.freeze

  def payload_for(vector)
    [vector[:payload_hex]].pack('H*')
  end

  def modules_for(cipher_key)
    [true, false].flat_map do |use_random_iv|
      [
        Pubnub::Crypto::CryptoModule.new_aes_cbc(cipher_key, use_random_iv),
        Pubnub::Crypto::CryptoModule.new_legacy(cipher_key, use_random_iv)
      ]
    end
  end

  def subscribe_formatter(crypto)
    formatter = Class.new do
      include Pubnub::SubscribeEvent::Formatter

      attr_accessor :crypto_module
    end.new
    formatter.crypto_module = crypto
    formatter
  end

  def history_event(include_token:, include_meta: false)
    client = Pubnub::Client.new(
      subscribe_key: 'demo',
      publish_key: 'demo',
      user_id: 'gcm-test',
      cipher_key: 'enigma'
    )
    Pubnub::History.new(
      { channel: 'demo', include_token: include_token, include_meta: include_meta },
      client
    )
  end

  def fetch_messages_event
    client = Pubnub::Client.new(
      subscribe_key: 'demo',
      publish_key: 'demo',
      user_id: 'gcm-test',
      cipher_key: 'enigma'
    )
    Pubnub::FetchMessages.new({ channels: ['demo'] }, client)
  end

  def tampered_base64(vector)
    payload = payload_for(vector).dup
    payload.setbyte(-1, payload.getbyte(-1) ^ 0xff)
    Base64.strict_encode64(payload)
  end

  describe 'shared vectors' do
    it 'decrypts binary payloads with both constructors and either random IV setting' do
      VECTORS.each do |vector|
        payload = payload_for(vector)
        modules_for(vector[:cipher_key]).each do |crypto|
          decrypted = crypto.decrypt(payload)
          expect(decrypted).not_to be_nil, vector[:name]
          expect(decrypted.b).to eq(vector[:plaintext].b), vector[:name]
        end
      end
    end

    it 'decrypts the same payloads after Base64 encoding' do
      VECTORS.each do |vector|
        encoded = Base64.strict_encode64(payload_for(vector))
        modules_for(vector[:cipher_key]).each do |crypto|
          decrypted = crypto.decrypt(Base64.strict_decode64(encoded))
          expect(decrypted).not_to be_nil, vector[:name]
          expect(decrypted.b).to eq(vector[:plaintext].b), vector[:name]
        end
      end
    end
  end

  describe 'OpenSSL arguments' do
    it 'passes the nonce, authentication tag, and ciphertext to AES-256-GCM' do
      vector = VECTORS.find { |candidate| candidate[:name] == 'hello' }
      payload = payload_for(vector)
      recorded = {}

      allow(OpenSSL::Cipher).to receive(:new).and_wrap_original do |original, algorithm|
        recorded[:algorithm] = algorithm
        cipher = original.call(algorithm)
        allow(cipher).to receive(:decrypt).and_wrap_original do |decrypt, *args|
          recorded[:decrypt] = true
          decrypt.call(*args)
        end
        allow(cipher).to receive(:key=).and_wrap_original do |setter, key|
          recorded[:key] = key
          setter.call(key)
        end
        allow(cipher).to receive(:iv=).and_wrap_original do |setter, iv|
          recorded[:iv] = iv
          setter.call(iv)
        end
        allow(cipher).to receive(:auth_tag=).and_wrap_original do |setter, tag|
          recorded[:auth_tag] = tag
          setter.call(tag)
        end
        allow(cipher).to receive(:update).and_wrap_original do |update, data|
          recorded[:ciphertext] = data
          update.call(data)
        end
        cipher
      end

      decrypted = Pubnub::Crypto::CryptoModule.new_aes_cbc('enigma', true).decrypt(payload)

      expect(decrypted.b).to eq('Hello world'.b)
      expect(recorded[:algorithm]).to eq('aes-256-gcm')
      expect(recorded[:decrypt]).to eq(true)
      expect(recorded[:key]).to eq(Digest::SHA256.digest('enigma'))
      expect(recorded[:iv].b).to eq(['0102030405060708090a0b0c'].pack('H*'))
      expect(recorded[:ciphertext].b).to eq(['ea1b5780788b593294f898'].pack('H*'))
      expect(recorded[:auth_tag].b).to eq(['dabd1d02d7219c77218ad262c4a9aecc'].pack('H*'))
    end
  end

  describe 'subscribe and history' do
    it 'decrypts Base64 JSON payloads through subscribe, history, and fetch_messages' do
      JSON_VECTORS.each do |vector|
        encoded = Base64.strict_encode64(payload_for(vector))
        expected = JSON.parse(vector[:plaintext])

        modules_for(vector[:cipher_key]).each do |crypto|
          formatter = subscribe_formatter(crypto)
          message = { channel: 'gcm-channel', payload: encoded }
          expect(formatter.send(:decipher_payload, message)).to eq(expected), vector[:name]

          bare = history_event(include_token: false)
          expect(bare.send(:decrypt_history, encoded, crypto)).to eq(expected), vector[:name]

          with_token = history_event(include_token: true)
          envelope = { 'message' => encoded }
          decrypted = with_token.send(:decrypt_history, envelope, crypto)
          expect(decrypted['message']).to eq(expected), vector[:name]
          expect(decrypted['decrypt_error']).to be_nil, vector[:name]

          fetched = fetch_messages_event.send(:decrypt_history, crypto, { 'message' => encoded })
          expect(fetched['message']).to eq(expected), vector[:name]
          expect(fetched['decrypt_error']).to be_nil, vector[:name]
        end
      end
    end

    it 'fails closed when the authentication tag is wrong' do
      encoded = tampered_base64(JSON_VECTORS.first)

      expect do
        modules_for('enigma').each do |crypto|
          message = { channel: 'gcm-channel', payload: encoded }
          expect(subscribe_formatter(crypto).send(:decipher_payload, message)).to eq(encoded)

          expect(history_event(include_token: false).send(:decrypt_history, encoded, crypto)).to eq(encoded)

          with_token = { 'message' => encoded }
          decrypted = history_event(include_token: true).send(:decrypt_history, with_token, crypto)
          expect(decrypted['message']).to eq(encoded)
          expect(decrypted['decrypt_error']).to eq(true)

          with_meta = { 'message' => encoded }
          decrypted_meta = history_event(include_token: false, include_meta: true).send(
            :decrypt_history, with_meta, crypto
          )
          expect(decrypted_meta['message']).to eq(encoded)
          expect(decrypted_meta['decrypt_error']).to eq(true)

          fetched = fetch_messages_event.send(:decrypt_history, crypto, { 'message' => encoded })
          expect(fetched['message']).to eq(encoded)
          expect(fetched['decrypt_error']).to eq(true)
        end
      end.to output(/Pubnub :: DECRYPTION ERROR: decryption error/).to_stdout
    end
  end

  describe 'invalid input' do
    let(:hello) { VECTORS.find { |vector| vector[:name] == 'hello' } }

    it 'returns nil for a bad authentication tag, a wrong key, a short nonce, and a short body' do
      tampered = payload_for(hello).dup
      tampered.setbyte(-1, tampered.getbyte(-1) ^ 0xff)
      short_nonce = ['504e4544014143474d0b'].pack('H*') + ("\x01" * 11) + ("\x00" * 16)
      short_body = ['504e4544014143474d0c'].pack('H*') + ("\x01" * 12) + ("\x00" * 15)

      modules_for('enigma').each do |crypto|
        expect(crypto.decrypt(tampered)).to be_nil
        expect(crypto.decrypt(short_nonce.b)).to be_nil
        expect(crypto.decrypt(short_body.b)).to be_nil
      end

      modules_for('other-key').each do |crypto|
        expect(crypto.decrypt(payload_for(hello))).to be_nil
      end
    end

    it 'logs a decryption error that does not include the key or plaintext' do
      tampered = payload_for(hello).dup
      tampered.setbyte(-1, tampered.getbyte(-1) ^ 0xff)
      crypto = Pubnub::Crypto::CryptoModule.new_aes_cbc('enigma', true)

      expect do
        expect(crypto.decrypt(tampered)).to be_nil
      end.to output("Pubnub :: DECRYPTION ERROR: decryption error\n").to_stdout
    end
  end

  describe 'encryption' do
    it 'keeps AES-CBC and legacy encryption and does not encrypt with AES-GCM' do
      [true, false].each do |use_random_iv|
        plain = 'Hello world'
        cbc = Pubnub::Crypto::CryptoModule.new_aes_cbc('enigma', use_random_iv)
        cbc_encrypted = cbc.encrypt(plain)
        expect(Pubnub::Crypto::CryptorHeader.parse(cbc_encrypted).identifier).to eq('ACRH')
        expect(cbc.decrypt(cbc_encrypted).b).to eq(plain.b)

        legacy = Pubnub::Crypto::CryptoModule.new_legacy('enigma', use_random_iv)
        legacy_encrypted = legacy.encrypt(plain)
        expect(legacy_encrypted.byteslice(0, 4)).not_to eq('PNED')
        expect(Pubnub::Crypto::CryptorHeader.parse(legacy_encrypted).identifier).to be_nil
        expect(legacy.decrypt(legacy_encrypted).b).to eq(plain.b)
      end

      expect do
        expect(described_class.new('enigma').encrypt('Hello world')).to be_nil
      end.to output("Pubnub :: ENCRYPTION ERROR: AES-GCM encryption is not available\n").to_stdout
    end
  end
end
