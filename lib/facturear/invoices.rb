# frozen_string_literal: true

module Facturear
  # Una factura es un hash con los nombres de ARCA. Solo `impTotal` es obligatorio: el resto sale de la
  # configuración del CUIT. Las fechas van como AAAAMMDD.
  #
  # - `cuit` o `cuitId`: CUIT emisor. Si no se manda, se usa el CUIT por defecto de la cuenta.
  # - `invoiceType`, `docTipo`, `iva[].id`: ver InvoiceType, DocType e IvaRate.
  # - `ptoVta`, `concepto` (1 productos, 2 servicios, 3 los dos), `description`.
  # - `docNro`, `clientName`, `clientAddress`, `condicionVenta`.
  # - `condicionIVAReceptorId`: 1 responsable inscripto, 5 consumidor final, 6 monotributo.
  # - `emailTo`: manda el PDF a estos mails cuando ARCA autoriza (hasta 5).
  # - `cbteFch`, `fchServDesde`, `fchServHasta`, `fchVtoPago`.
  # - `monId` (PES, DOL, 060) y `monCotiz`.
  # - `impNeto`, `impIVA`, `impTrib`, `impTotConc`, `impOpEx`.
  # - `iva`: [{ id:, baseImp:, importe: }]
  # - `tributos`: [{ id:, desc:, baseImp:, alic:, importe: }]
  # - `opcionales`: [{ id:, valor: }]
  # - `compradores`: [{ docTipo:, docNro:, porcentaje: }]
  # - `periodoAsoc`: { fchDesde:, fchHasta: }
  # - `actividades`: [{ id: }]
  # - `items`: [{ description:, quantity:, unitPrice:, discount:, ivaRate:, subtotal: }]
  # - `cbtesAsoc`: [{ tipo:, ptoVta:, nro:, cuit:, cbteFch: }]. ARCA los exige en notas de crédito y débito.
  # - `export`: cliente del exterior, para la Factura E: { country:, countryCuit:, clientAddress:, kind:, taxId:,
  #   language:, paymentDate:, paymentTerms:, incoterms:, incotermsDetail:, permit:, paidInSameCurrency:, commercialNotes: }
  class Invoices
    # @private
    def initialize(client)
      @client = client
    end

    # Encola una factura. Responde enseguida, antes que ARCA: el resultado llega al lote o por webhook.
    # Guardá `idempotencyKey` de la respuesta: reenviar con la misma clave no duplica la factura.
    def create(invoice, idempotency_key: nil)
      @client.queue('POST', '/api/invoices', Fields.without_nil(invoice), idempotency_key)
    end

    # Encola de 1 a 500 facturas en un lote. La clave vale para el lote entero.
    def create_batch(invoices, idempotency_key: nil)
      @client.queue('POST', '/api/invoices', Fields.without_nil(invoices.to_a), idempotency_key)
    end

    # Emite una factura y espera a ARCA hasta `wait` segundos, consultando cada `poll`. Devuelve la factura
    # autorizada, o lanza InvoiceRejectedError si la rechazó y BatchTimeoutError si tarda más.
    def create_and_wait(invoice, idempotency_key: nil, wait: 60, poll: 1)
      @client.batches.first_invoice(create(invoice, idempotency_key: idempotency_key), wait, poll)
    end

    # Busca facturas. Filtros: page, limit (de 1 a 100), status (success, error, processing), cuit, cuitId,
    # comprobante (el número, sin el punto de venta), tipo, receptor y search.
    def list(**params)
      @client.json('GET', '/api/invoices', query: params)
    end

    def get(id)
      @client.json('GET', "/api/invoices/#{Fields.segment(id)}")
    end

    # El PDF del comprobante.
    def pdf(id)
      @client.request('GET', "/api/invoices/#{Fields.segment(id)}/pdf", query: { download: true }, accept: 'application/pdf').data
    end

    # La respuesta de ARCA en XML.
    def xml(id)
      data = @client.request('GET', "/api/invoices/#{Fields.segment(id)}/xml", accept: 'application/xml').data
      data.dup.force_encoding(Encoding::UTF_8)
    end

    # Manda el PDF por mail, a entre 1 y 5 direcciones.
    def email(id, to, message: nil)
      @client.json('POST', "/api/invoices/#{Fields.segment(id)}/email", body: Fields.without_nil(to: to, message: message))
    end

    # Anula la factura entera con una nota de crédito. En producción no se puede deshacer.
    def void(id, idempotency_key: nil)
      @client.queue('POST', "/api/invoices/#{Fields.segment(id)}/credit-note", nil, idempotency_key)
    end

    # Anula la factura y espera la nota de crédito autorizada.
    def void_and_wait(id, idempotency_key: nil, wait: 60, poll: 1)
      @client.batches.first_invoice(void(id, idempotency_key: idempotency_key), wait, poll)
    end
  end
end
