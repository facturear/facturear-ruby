# frozen_string_literal: true

module Facturear
  class Batches
    # @private
    def initialize(client)
      @client = client
    end

    def get(id)
      @client.json('GET', "/api/invoices/batches/#{Fields.segment(id)}")
    end

    # Filtros: page y limit.
    def list(**params)
      @client.json('GET', '/api/invoices/batches', query: params)
    end

    # Agrega facturas a un lote que todavía no terminó.
    def add(id, invoices, idempotency_key: nil)
      @client.queue('PATCH', "/api/invoices/batches/#{Fields.segment(id)}", Fields.without_nil(invoices.to_a), idempotency_key)
    end

    # Vuelve a encolar un ítem en error, con los mismos datos. Hasta 5 veces por ítem.
    def retry_item(batch_id, item_id)
      @client.json('POST', "/api/invoices/batches/#{Fields.segment(batch_id)}/items/#{Fields.segment(item_id)}/retry")
    end

    # Espera hasta `wait` segundos a que el lote termine, con o sin errores.
    def wait(id, wait: 60, poll: 1)
      deadline = now + wait
      loop do
        batch = get(id)
        return batch unless %w[pending processing].include?(batch[:status])

        left = deadline - now
        raise BatchTimeoutError, id if left <= 0

        sleep([poll, left].min)
      end
    end

    # @private
    def first_invoice(queued, wait, poll)
      batch = wait(queued[:batchId], wait: wait, poll: poll)
      item = batch[:items].first or raise Error, "El lote #{batch[:id]} no tiene facturas"
      invoice_id = item[:responseBody][:invoiceId] if item[:responseBody].is_a?(Hash)
      unless item[:status] == 'completed' && invoice_id.is_a?(String)
        raise InvoiceRejectedError.new(Facturear.error_messages_of(item), batch[:id], item)
      end

      @client.invoices.get(invoice_id)
    rescue Error => e
      # La factura ya está encolada: para no duplicarla hay que reintentar con esta clave
      e.idempotency_key = queued[:idempotencyKey]
      raise
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
