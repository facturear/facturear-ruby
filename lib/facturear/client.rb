# frozen_string_literal: true

require 'erb'
require 'json'
require 'net/http'
require 'openssl'
require 'securerandom'
require 'uri'
require 'zlib'

module Facturear
  Response = Struct.new(:status, :headers, :data)

  # Cliente de la API de facture.ar. La clave define el entorno: `test_sk_` prueba, `prod_sk_` emite de verdad.
  # Las respuestas son hashes con los nombres de la API como símbolos: `factura[:voucherNumber]`.
  class Client
    MAX_WAIT = 60
    NETWORK_ERRORS = [
      SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError, Zlib::Error,
      Net::OpenTimeout, Net::ReadTimeout, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError,
      *(Net::WriteTimeout if defined?(Net::WriteTimeout)) # Ruby 2.6
    ].freeze
    # Antes de Ruby 3, Net::HTTP da por buena una respuesta cortada: el largo se controla acá
    CHECKS_LENGTH = !Net::HTTP.method_defined?(:ignore_eof=)
    private_constant :MAX_WAIT, :NETWORK_ERRORS, :CHECKS_LENGTH

    attr_reader :invoices, :batches, :webhooks

    # `api_key` sale por defecto de la variable de entorno FACTUREAR_API_KEY. `timeout` son los segundos que se
    # espera al servidor en cada pedido y `max_retries`, los reintentos ante cortes, 5xx y 429.
    def initialize(api_key: nil, base_url: 'https://www.facture.ar', timeout: 30, max_retries: 3)
      @api_key = (api_key || ENV['FACTUREAR_API_KEY']).to_s.strip
      if @api_key.empty?
        raise Error, 'Falta la API key. Creala en https://www.facture.ar/app/api-keys y pasala en api_key o en FACTUREAR_API_KEY.'
      end
      raise Error, 'La API key tiene espacios, saltos de línea u otros caracteres inválidos.' unless @api_key =~ /\A[!-~]+\z/

      @base_url = base_url.sub(%r{/+\z}, '')
      @timeout = timeout
      @max_retries = max_retries
      @invoices = Invoices.new(self)
      @batches = Batches.new(self)
      @webhooks = Webhooks.new(self)
    end

    # Sin la API key, para que no termine en un log.
    def inspect
      "#<#{self.class} base_url=#{@base_url.inspect}>"
    end

    # Un pedido a la API, con reintentos. Sirve para operaciones que el SDK todavía no cubre.
    def request(method, path, query: {}, body: nil, idempotency_key: nil, accept: 'application/json')
      method = method.to_s.upcase
      uri = URI(@base_url + path)
      query = query.reject { |_, value| value.nil? }
      uri.query = URI.encode_www_form(query) unless query.empty?
      payload = JSON.generate(plain(body)) unless body.nil?
      headers = { 'x-api-key' => @api_key, 'accept' => accept, 'user-agent' => "facturear-ruby/#{VERSION}" }
      headers['content-type'] = 'application/json' if payload
      if idempotency_key
        unless idempotency_key =~ /\A[ -~]{1,255}\z/
          raise Error, 'La clave de idempotencia tiene que tener entre 1 y 255 caracteres, sin acentos.'
        end

        headers['idempotency-key'] = idempotency_key
      end
      # Un POST sin clave podría repetir la operación: ese no se reintenta ante un corte o un 5xx
      repeatable = method != 'POST' || !idempotency_key.nil?

      attempt = -1
      loop do
        attempt += 1
        last = attempt >= @max_retries
        begin
          response = perform(method, uri, headers, payload)
        rescue *NETWORK_ERRORS
          raise ConnectionError.new("No hubo respuesta de #{uri.host}", idempotency_key: idempotency_key) if last || !repeatable

          sleep(backoff(attempt))
          next
        end
        return response if response.status.between?(200, 299)

        problem = parse_problem(response.data)
        code = (problem[:code] || "http_#{response.status}").to_s
        retry_after = response.headers['retry-after'].to_s[/\A\d+(\.\d+)?\z/]&.to_f
        again = (response.status == 429 && retry_after) ||
                (response.status == 409 && code == 'IDEMPOTENCY_KEY_IN_PROGRESS') ||
                (response.status >= 500 && repeatable)
        if last || !again
          message = problem[:detail] || problem[:message] || problem[:error] || "HTTP #{response.status}"
          raise ApiError.new(response.status, code, message.to_s, resolution: problem[:resolution], body: problem, idempotency_key: idempotency_key)
        end
        sleep(retry_after ? [retry_after, MAX_WAIT].min : backoff(attempt))
      end
    end

    # Igual que `request`, con la respuesta JSON ya leída.
    def json(method, path, query: {}, body: nil)
      decode(request(method, path, query: query, body: body))
    end

    # @private
    def queue(method, path, body, idempotency_key)
      key = idempotency_key || SecureRandom.uuid
      response = request(method, path, body: body, idempotency_key: key)
      queued = decode(response, key)
      raise not_json(response, key) unless queued.is_a?(Hash)

      queued.merge(idempotencyKey: key, replayed: response.headers['idempotent-replayed'] == 'true')
    end

    private

    # Net::HTTP no sigue redirecciones: la API key no sale para otro servidor.
    def perform(method, uri, headers, payload)
      http = Net::HTTP.new(uri.hostname, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = http.read_timeout = @timeout
      http.write_timeout = @timeout if http.respond_to?(:write_timeout=)
      # De los reintentos se ocupa `request`. Antes de Ruby 2.5 no se puede apagar, pero nunca repite un POST ni un PATCH
      http.max_retries = 0 if http.respond_to?(:max_retries=)
      if CHECKS_LENGTH
        headers = headers.merge('accept-encoding' => 'identity')
      else
        http.ignore_eof = false # una respuesta cortada es un corte, no una respuesta
      end
      request = Net::HTTPGenericRequest.new(method, !payload.nil?, true, uri, headers)
      if payload
        request.body = payload
      elsif method == 'POST'
        request['content-length'] = '0'
      end
      response = http.request(request)
      data = response.body.to_s
      raise EOFError, 'La respuesta llegó cortada' if CHECKS_LENGTH && data.bytesize < response['content-length'].to_i

      Response.new(response.code.to_i, response.each_header.to_h, data)
    end

    # BigDecimal y Rational saldrían como texto, y la API espera números.
    def plain(value)
      case value
      when Hash then value.each_with_object({}) { |(name, entry), out| out[name] = plain(entry) }
      when Array then value.map { |entry| plain(entry) }
      when Integer, Float then value
      when Numeric then value == value.to_i ? value.to_i : value.to_f
      else value
      end
    end

    def decode(response, idempotency_key = nil)
      body = JSON.parse(response.data.dup.force_encoding(Encoding::UTF_8), symbolize_names: true)
      raise not_json(response, idempotency_key) unless body.is_a?(Hash) || body.is_a?(Array)

      body
    rescue JSON::ParserError
      raise not_json(response, idempotency_key)
    end

    def not_json(response, idempotency_key)
      ApiError.new(response.status, "http_#{response.status}", 'La respuesta no es el JSON esperado', idempotency_key: idempotency_key)
    end

    def parse_problem(data)
      body = JSON.parse(data.dup.force_encoding(Encoding::UTF_8), symbolize_names: true)
      body.is_a?(Hash) ? body : {}
    rescue JSON::ParserError
      {}
    end

    def backoff(attempt)
      [0.5 * (2**attempt), 8].min * rand(0.75..1.25)
    end
  end

  # @private
  module Fields
    module_function

    def segment(id)
      ERB::Util.url_encode(id.to_s)
    end

    def without_nil(value)
      case value
      when Hash then value.each_with_object({}) { |(name, entry), out| out[name] = without_nil(entry) unless entry.nil? }
      when Array then value.map { |entry| without_nil(entry) }
      else value
      end
    end
  end
  private_constant :Fields
end
