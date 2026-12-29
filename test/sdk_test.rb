# frozen_string_literal: true

# Corre contra test/mock_server.py (python3 test/mock_server.py) o la URL de FACTUREAR_TEST_BASE_URL.
require 'bigdecimal'
require 'minitest/autorun'
require 'securerandom'
require 'socket'
require 'facturear'

class SdkTest < Minitest::Test
  BASE_URL = ENV.fetch('FACTUREAR_TEST_BASE_URL', 'http://127.0.0.1:8765')

  def client(api_key = 'test_sk_mock', **options)
    Facturear::Client.new(api_key: api_key, base_url: BASE_URL, **options)
  end

  def api
    @api ||= client
  end

  def test_emite_y_espera_el_cae
    invoice = api.invoices.create_and_wait({ impTotal: 15_000, description: 'Clase de guitarra' }, poll: 0.01)
    assert_equal 'success', invoice[:status]
    assert_equal %w[75123456789012 20270110], Facturear.cae_of(invoice).to_a
    assert_equal '20270110', Facturear.cae_of(invoice).expires_at
    assert_nil Facturear.cae_of(invoice.merge(feCabResp: nil))
    assert_equal invoice, api.invoices.get(invoice[:id])
  end

  def test_la_misma_clave_no_duplica_la_factura
    key = SecureRandom.uuid
    first = api.invoices.create({ impTotal: 100 }, idempotency_key: key)
    second = api.invoices.create({ 'impTotal' => 100 }, idempotency_key: key)
    assert_equal first[:batchId], second[:batchId]
    assert_equal [false, true, key], [first[:replayed], second[:replayed], second[:idempotencyKey]]
    error = assert_raises(Facturear::ApiError) { api.invoices.create({ impTotal: 200 }, idempotency_key: key) }
    assert_equal [422, 'IDEMPOTENCY_KEY_REUSED', key], [error.status, error.code, error.idempotency_key]
  end

  def test_reintenta_un_503_un_429_y_un_corte_sin_duplicar
    assert_equal false, api.invoices.create({ impTotal: 1, description: 'flaky' })[:replayed]
    assert_equal false, api.invoices.create({ impTotal: 1, description: 'rate' })[:replayed]
    # La primera vez se encoló y se cortó la conexión: el reintento recibe esa misma respuesta
    assert_equal true, api.invoices.create({ impTotal: 1, description: 'drop' })[:replayed]
  end

  def test_sin_reintentos_un_corte_avisa_con_la_clave_usada
    once = client(max_retries: 0)
    key = "pedido-#{SecureRandom.uuid}"
    error = assert_raises(Facturear::ConnectionError) do
      once.invoices.create({ impTotal: 1, description: 'drop' }, idempotency_key: key)
    end
    assert_equal key, error.idempotency_key
    refute_nil error.cause
  end

  def test_un_rechazo_de_arca_trae_el_motivo
    error = assert_raises(Facturear::InvoiceRejectedError) do
      api.invoices.create_and_wait({ impTotal: 1, description: 'reject' }, poll: 0.01)
    end
    assert_match(/\A10016/, error.messages.first)
    assert_match(/\A10016/, error.message)
    assert_match(/\Abat_/, error.batch_id)
    assert_equal 'error', error.item[:status]
  end

  def test_si_el_lote_no_termina_avisa_cual_es
    error = assert_raises(Facturear::BatchTimeoutError) do
      api.invoices.create_and_wait({ impTotal: 1, description: 'stuck' }, wait: 0.03, poll: 0.01)
    end
    assert_match(/\Abat_/, error.batch_id)
    assert_includes error.message, 'no la emitas de nuevo'
  end

  def test_los_errores_de_la_api_traen_codigo_y_que_hacer
    error = assert_raises(Facturear::ApiError) { api.invoices.create({ impTotal: 1, description: 'plan' }) }
    assert_equal [403, 'PLAN_REQUIRED'], [error.status, error.code]
    assert_equal 'https://www.facture.ar/app/planes', error.body[:upgradeUrl]
    refute_empty error.resolution
    error = assert_raises(Facturear::ApiError) { api.invoices.create({ impTotal: 0 }) }
    assert_equal [400, 1], [error.status, error.details.length]
    error = assert_raises(Facturear::ApiError) { client('mala').invoices.list }
    assert_equal [401, 'unauthorized'], [error.status, error.code]
  end

  def test_lotes_crear_agregar_esperar_y_reintentar
    queued = api.invoices.create_batch([{ impTotal: 10 }, { impTotal: 20, description: 'reject' }])
    api.batches.add(queued[:batchId], [{ impTotal: 30 }])
    batch = api.batches.wait(queued[:batchId], poll: 0.01)
    assert_equal ['completed_with_errors', 2, 1], batch.values_at(:status, :successfulItems, :failedItems)
    failed = batch[:items].find { |item| item[:status] == 'error' }
    assert_equal 'pending', api.batches.retry_item(batch[:id], failed[:id])[:newStatus]
    assert_equal 'completed', api.batches.wait(batch[:id], poll: 0.01)[:status]
    assert_equal 1, api.batches.list(limit: 1)[:batches].length
  end

  def test_listar_pdf_xml_mail_y_anular
    invoice = api.invoices.create_and_wait({ impTotal: 500, clientName: 'Ana Ñandú' }, poll: 0.01)
    page = api.invoices.list(receptor: 'Ñandú', limit: 5, status: 'success')
    assert_equal invoice[:id], page[:invoices].first[:id]
    assert_equal 5, page[:pagination][:limit]
    assert_equal '%PDF-', api.invoices.pdf(invoice[:id])[0, 5]
    assert_includes api.invoices.xml(invoice[:id]), 'FECAESolicitarResponse'
    assert_equal ['ana@example.com'], api.invoices.email(invoice[:id], ['ana@example.com'])[:to]
    credit_note = api.invoices.void_and_wait(invoice[:id], poll: 0.01)
    assert_equal Facturear::InvoiceType::NOTA_CREDITO_C, credit_note[:invoiceType]
    error = assert_raises(Facturear::ApiError) { api.invoices.void(invoice[:id]) }
    assert_equal 409, error.status
    refute_nil error.body[:creditNoteId]
  end

  def test_webhooks_administrar
    hook = { url: 'https://example.com/facturear', events: ['invoice.completed'] }
    error = assert_raises(Facturear::ApiError) { api.webhooks.create(hook) }
    assert_equal 'TEST_KEY_READ_ONLY', error.code
    production = client('prod_sk_mock')
    created = production.webhooks.create(hook)
    assert_equal 'whsec_mock', created[:secret]
    updated = production.webhooks.update(created[:id], { isActive: false, headers: nil })
    assert_equal [false, nil], updated.fetch_values(:isActive, :headers)
    assert_includes production.webhooks.list.map { |item| item[:id] }, created[:id]
    assert_equal({ success: true }, production.webhooks.delete(created[:id]))
  end

  def test_webhooks_verificar_la_firma
    body = '{"id":"evt_1","event":"invoice.completed","nota":"ñ"}'
    signature = 't=1700000000,v1=2f31fa4796029b784fe9935a545ef51042e48ecc01c8635cd97ccb195532bbfa'
    now = 1_700_000_100
    verify = ->(*args, **options) { Facturear.verify_webhook(*args, now: now, **options) }
    assert_equal 'evt_1', verify.call(body, signature, 'whsec_test')[:id]
    assert_equal 'ñ', verify.call(body.b, signature, 'whsec_test')[:nota]
    assert_equal 'evt_1', verify.call(body, signature.sub('v1=', 'v1=00,v1='), 'whsec_test')[:id]
    assert_equal 'evt_1', Facturear.verify_webhook(body, signature, 'whsec_test', tolerance: 0)[:id]
    [["#{body} ", signature, 'whsec_test'], [body, signature, 'whsec_otro'], [body, signature, '']].each do |args|
      assert_raises(Facturear::WebhookSignatureError) { verify.call(*args) }
    end
    [1_700_000_301, 1_699_999_699].each do |late|
      assert_raises(Facturear::WebhookSignatureError) { verify.call(body, signature, 'whsec_test', now: late) }
    end
    [nil, '', 't=1700000000', 'v1=00', 't=x,v1=zz'].each do |bad|
      assert_raises(Facturear::WebhookSignatureError) { verify.call(body, bad, 'whsec_test') }
    end
  end

  def test_configuracion
    previous = ENV.delete('FACTUREAR_API_KEY')
    error = assert_raises(Facturear::Error) { Facturear::Client.new }
    assert_includes error.message, 'https://www.facture.ar/app/api-keys'
    ENV['FACTUREAR_API_KEY'] = "test_sk_mock\n"
    from_env = Facturear::Client.new(base_url: "#{BASE_URL}/")
    assert_equal 1, from_env.invoices.list(limit: 1)[:pagination][:limit]
    refute_includes from_env.inspect + from_env.invoices.inspect, 'test_sk_mock'
    error = assert_raises(Facturear::Error) { client("test_sk_\nmock") }
    refute_includes error.message, 'mock'
    # Una clave vacía suele ser una variable sin cargar: mandarla igual dejaría la factura sin protección
    assert_raises(Facturear::Error) { api.invoices.create({ impTotal: 1 }, idempotency_key: '') }
    assert_raises(Facturear::Error) { api.invoices.create({ impTotal: 1 }, idempotency_key: 'x' * 256) }
  ensure
    ENV['FACTUREAR_API_KEY'] = previous
  end

  def test_motivo_de_un_item_en_error
    assert_equal ['10015: DocNro'], Facturear.error_messages_of({ responseBody: { errorMessages: '10015: DocNro' } })
    assert_equal ['a', '{"code":1}'], Facturear.error_messages_of({ responseBody: { errorMessages: ['a', { code: 1 }] } })
    assert_equal ['Sin punto de venta'], Facturear.error_messages_of({ responseBody: { error: 'Sin punto de venta' } })
    assert_empty Facturear.error_messages_of({ responseBody: nil })
  end

  # Un servidor que contesta lo que se le pide, para lo que el mock no cubre.
  def servidor(*answers)
    server = TCPServer.new('127.0.0.1', 0)
    received = []
    thread = Thread.new do
      loop do
        socket = server.accept
        request_line = socket.gets.chomp
        headers = {}
        while (line = socket.gets.chomp) != ''
          name, value = line.split(': ', 2)
          headers[name.downcase] = value
        end
        received << [request_line, headers, socket.read(headers['content-length'].to_i)]
        status, extra, body = answers[[received.length, answers.length].min - 1]
        extra += "Content-Length: #{body.bytesize}\r\n" unless extra.include?('Content-Length')
        socket.write("HTTP/1.1 #{status} X\r\n#{extra}Connection: close\r\n\r\n#{body}")
        socket.close
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}", received
  ensure
    thread&.kill
    server&.close
  end

  def stub(url, **options)
    Facturear::Client.new(api_key: 'test_sk_mock', base_url: url, **options)
  end

  def test_el_pedido_sale_como_lo_espera_la_api
    servidor([200, '', '{"status":"processing","batchId":"bat_1"}']) do |url, received|
      stub(url).invoices.create({
        impTotal: BigDecimal('12100.10'),
        impNeto: BigDecimal('10000.00'),
        docTipo: Facturear::DocType::CUIT,
        docNro: 20_301_112_227,
        iva: [{ id: Facturear::IvaRate::IVA_21, baseImp: 0.1, importe: 2100 }],
        clientName: nil
      })
      stub(url).invoices.void('inv/1 ñ')
      stub(url).invoices.list(status: nil, receptor: 'Ana & Ñ')
      (_, headers, body), (void_line, void_headers, _), (list_line, _, _) = received
      assert_equal '{"impTotal":12100.1,"impNeto":10000,"docTipo":80,"docNro":20301112227,' \
                   '"iva":[{"id":5,"baseImp":0.1,"importe":2100}]}', body
      assert_equal 'application/json', headers['content-type']
      assert_match(%r{\Afacturear-ruby/}, headers['user-agent'])
      assert_match(/\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/, headers['idempotency-key'])
      assert_equal 'POST /api/invoices/inv%2F1%20%C3%B1/credit-note HTTP/1.1', void_line
      assert_equal [nil, '0'], void_headers.values_at('content-type', 'content-length')
      assert_equal 'GET /api/invoices?receptor=Ana+%26+%C3%91 HTTP/1.1', list_line
    end
  end

  def test_que_se_reintenta_y_que_no
    attempts = lambda do |answer, &call|
      servidor(answer) do |url, received|
        error = assert_raises(Facturear::ApiError) { call.call(stub(url, max_retries: 1)) }
        [error.code, received.length]
      end
    end
    # Un mail sin clave de idempotencia se podría mandar dos veces
    assert_equal ['http_502', 1], attempts.call([502, '', '<html>']) { |api| api.invoices.email('inv_1', 'ana@example.com') }
    assert_equal ['http_502', 2], attempts.call([502, '', '<html>']) { |api| api.invoices.create({ impTotal: 1 }) }
    assert_equal ['http_429', 1], attempts.call([429, '', '{}']) { |api| api.invoices.list }
    busy = [409, '', '{"code":"IDEMPOTENCY_KEY_IN_PROGRESS"}']
    assert_equal ['IDEMPOTENCY_KEY_IN_PROGRESS', 2], attempts.call(busy) { |api| api.invoices.create({ impTotal: 1 }) }
    # Tampoco si el pedido se arma a mano en minúscula
    assert_equal ['http_502', 1], attempts.call([502, '', '<html>']) { |api| api.request('post', '/api/x') }
    # Una redirección no se sigue: la API key no sale para otro servidor
    assert_equal ['http_302', 1], attempts.call([302, "Location: http://127.0.0.1:9/\r\n", '']) { |api| api.invoices.list }
  end

  def test_una_respuesta_cortada_es_un_corte
    servidor([200, "Content-Length: 500\r\n", '{"status":"processing","batchId":"bat_1"}']) do |url, received|
      error = assert_raises(Facturear::ConnectionError) do
        stub(url, max_retries: 1).invoices.create({ impTotal: 1 }, idempotency_key: 'pedido-3')
      end
      assert_equal ['pedido-3', 2], [error.idempotency_key, received.length]
    end
  end

  def test_una_respuesta_que_no_es_el_json_esperado_conserva_la_clave
    ['<html>', '', '[]', '1'].each do |body|
      servidor([200, '', body]) do |url, _|
        error = assert_raises(Facturear::ApiError) { stub(url).invoices.create({ impTotal: 1 }, idempotency_key: 'pedido-4') }
        assert_equal ['http_200', 'pedido-4'], [error.code, error.idempotency_key]
      end
    end
  end

  def test_un_error_al_esperar_conserva_la_clave
    servidor([200, '', '{"status":"processing","batchId":"bat_1"}'], [500, '', '']) do |url, _|
      error = assert_raises(Facturear::ApiError) do
        stub(url, max_retries: 0).invoices.create_and_wait({ impTotal: 1 }, idempotency_key: 'pedido-2')
      end
      assert_equal [500, 'pedido-2'], [error.status, error.idempotency_key]
    end
    { 'reject' => 60, 'stuck' => 0.03 }.each do |description, wait|
      key = SecureRandom.uuid
      error = assert_raises(Facturear::InvoiceRejectedError, Facturear::BatchTimeoutError) do
        api.invoices.create_and_wait({ impTotal: 1, description: description }, idempotency_key: key, wait: wait, poll: 0.01)
      end
      assert_equal key, error.idempotency_key
    end
  end
end
