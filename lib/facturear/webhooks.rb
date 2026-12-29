# frozen_string_literal: true

module Facturear
  # Eventos: invoice.completed, invoice.failed, batch.completed, draft.review_required, dfe.message.received
  # y tax_account.updated.
  class Webhooks
    # @private
    def initialize(client)
      @client = client
    end

    def list
      @client.json('GET', '/api/webhooks')
    end

    # `webhook` es { url:, events:, headers: }. Necesita una clave de producción. `secret` viene una sola vez: guardalo.
    def create(webhook)
      @client.json('POST', '/api/webhooks', body: webhook)
    end

    # `changes` puede llevar url, events, headers (nil los borra) e isActive.
    def update(id, changes)
      @client.json('PUT', "/api/webhooks/#{Fields.segment(id)}", body: changes)
    end

    def delete(id)
      @client.json('DELETE', "/api/webhooks/#{Fields.segment(id)}")
    end
  end
end
