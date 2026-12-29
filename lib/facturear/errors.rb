# frozen_string_literal: true

module Facturear
  # Base de todos los errores del SDK.
  class Error < StandardError
    # La clave del pedido, si llevaba una. Reintentá con la misma: con otra saldría una segunda factura.
    attr_accessor :idempotency_key
  end

  # La API respondió con un error. `code` es estable: usalo para decidir qué hacer.
  class ApiError < Error
    attr_reader :status, :code
    # Qué conviene hacer, en palabras de la API.
    attr_reader :resolution
    # La respuesta completa.
    attr_reader :body

    def initialize(status, code, message, resolution: nil, body: {}, idempotency_key: nil)
      super(message)
      @status = status
      @code = code
      @resolution = resolution
      @body = body
      @idempotency_key = idempotency_key
    end

    # Errores de validación, si los hay.
    def details
      body[:details]
    end
  end

  # No hubo respuesta: se cortó la conexión o se acabó el tiempo. El motivo está en `cause`.
  class ConnectionError < Error
    def initialize(message, idempotency_key: nil)
      super(message)
      @idempotency_key = idempotency_key
    end
  end

  # ARCA rechazó la factura, o no pasó la validación. Corregila y mandala con una clave nueva.
  class InvoiceRejectedError < Error
    attr_reader :messages, :batch_id, :item

    def initialize(messages, batch_id, item)
      super(messages.empty? ? 'La factura fue rechazada' : messages.join('; '))
      @messages = messages
      @batch_id = batch_id
      @item = item
    end
  end

  # El lote no terminó en el tiempo pedido. La factura todavía puede salir autorizada: seguí el lote
  # con `batches.wait(error.batch_id)` y no la emitas de nuevo con otra clave.
  class BatchTimeoutError < Error
    attr_reader :batch_id

    def initialize(batch_id)
      super("El lote #{batch_id} no terminó a tiempo. Seguilo con batches.wait: " \
            'la factura todavía puede salir autorizada, no la emitas de nuevo.')
      @batch_id = batch_id
    end
  end

  # La firma del aviso falta, no coincide o es vieja.
  class WebhookSignatureError < Error; end
end
