# frozen_string_literal: true

require 'digest'

module Pubnub
  module Crypto
    # AES-256-GCM cryptor.
    #
    # Decrypts <i>ACGM</i> payloads produced by other PubNub SDKs. The cipher
    # key is hashed with SHA-256. Header metadata is the 12-byte nonce, and the
    # 16-byte authentication tag is appended to the ciphertext.
    #
    # Encryption is not available. Factories keep <i>AesCbcCryptor</i> or
    # <i>LegacyCryptor</i> as the cryptor that writes new data.
    class AesGcmCryptor < Cryptor
      # Cryptor identifier encoded into the PNED header.
      IDENTIFIER = 'ACGM'

      # Length (in bytes) of the nonce stored as cryptor metadata.
      NONCE_SIZE = 12

      # Length (in bytes) of the authentication tag appended to the ciphertext.
      TAG_SIZE = 16

      # Create AES-256-GCM cryptor instance.
      #
      # @param cipher_key [String] Key for data <i>decryption</i>.
      def initialize(cipher_key)
        @cipher_key = Digest::SHA256.digest(cipher_key)
        super()
      end

      def identifier
        IDENTIFIER
      end

      def encrypt(_data)
        puts 'Pubnub :: ENCRYPTION ERROR: AES-GCM encryption is not available'
        nil
      end

      def decrypt(data)
        ciphertext, tag = ciphertext_and_tag(data)
        return decryption_error if ciphertext.nil?

        cipher = OpenSSL::Cipher.new('aes-256-gcm').decrypt
        cipher.key = @cipher_key
        cipher.iv = data.metadata
        cipher.auth_tag = tag
        cipher.auth_data = ''.b

        # Ruby 3.0 OpenSSL raises ArgumentError from #update when the
        # ciphertext is empty. #final still checks the authentication tag.
        decrypted = ''.b
        decrypted << cipher.update(ciphertext) unless ciphertext.empty?
        decrypted << cipher.final
        decrypted
      rescue StandardError
        decryption_error
      end

      private

      def ciphertext_and_tag(data)
        metadata = data.metadata
        body = data.data
        return if metadata.nil? || metadata.bytesize != NONCE_SIZE
        return if body.nil? || body.bytesize < TAG_SIZE

        [
          body.byteslice(0, body.bytesize - TAG_SIZE),
          body.byteslice(-TAG_SIZE, TAG_SIZE)
        ]
      end

      def decryption_error
        puts 'Pubnub :: DECRYPTION ERROR: decryption error'
        nil
      end
    end
  end
end
