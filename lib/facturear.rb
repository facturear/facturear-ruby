# frozen_string_literal: true

require 'json'
require 'openssl'

require_relative 'facturear/version'
require_relative 'facturear/constants'
require_relative 'facturear/errors'
require_relative 'facturear/client'
require_relative 'facturear/invoices'
require_relative 'facturear/batches'
require_relative 'facturear/webhooks'

# SDK de facture.ar: facturas electrónicas de ARCA (ex AFIP) con CAE.
module Facturear
  # `expires_at` es el vencimiento, AAAAMMDD.
  Cae = Struct.new(:cae, :expires_at)

  module_function

  # El CAE y su vencimiento, o nil si ARCA no la autorizó.
  def cae_of(invoice)
    detail = invoice.dig(:feCabResp, :FeDetResp, :FECAEDetResponse)
    first = detail.is_a?(Array) ? detail.first : detail
    Cae.new(first[:CAE].to_s, first[:CAEFchVto].to_s) if first && first[:CAE]
  end

  # Por qué falló un ítem de un lote.
  def error_messages_of(item)
    response = item[:responseBody].is_a?(Hash) ? item[:responseBody] : {}
    reason = response.values_at(:errorMessages, :error).find { |value| ![nil, '', []].include?(value) }
    entries = reason.is_a?(Array) ? reason : [reason].compact
    entries.map { |entry| entry.is_a?(String) ? entry : entry.to_json }
  end

  # Verifica el header `Facturear-Signature` y devuelve el aviso.
  #
  # `raw_body` es el cuerpo tal como llegó, antes de cualquier `JSON.parse`. `tolerance` es la antigüedad
  # máxima en segundos: 0 la ignora. `now` es la hora actual en segundos, para pruebas.
  def verify_webhook(raw_body, signature, secret, tolerance: 300, now: Time.now.to_i)
    raise WebhookSignatureError, 'Falta el secreto de firma (whsec_...)' if secret.to_s.empty?

    pairs = signature.to_s.split(',').map { |part| part.strip.split('=', 2) }
    timestamp = pairs.reverse.find { |key, value| key == 't' && value =~ /\A[0-9]+\z/ }&.last
    received = pairs.map { |key, value| value.to_s.downcase if key == 'v1' }.compact - ['']
    raise WebhookSignatureError, 'El header Facturear-Signature falta o está mal formado' if timestamp.nil? || received.empty?

    expected = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.".b + raw_body.b)
    raise WebhookSignatureError, 'La firma no coincide' if received.none? { |value| same?(value, expected) }
    if tolerance.positive? && (now - timestamp.to_i).abs > tolerance
      raise WebhookSignatureError, 'La hora del aviso está fuera de la tolerancia'
    end

    JSON.parse(raw_body.dup.force_encoding(Encoding::UTF_8), symbolize_names: true)
  end

  # Compara los resúmenes, así el tiempo no dice en qué carácter difieren. OpenSSL.secure_compare es de Ruby 3.
  def same?(one, other)
    OpenSSL::Digest::SHA256.digest(one) == OpenSSL::Digest::SHA256.digest(other)
  end
  private_class_method :same?
end
