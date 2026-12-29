# frozen_string_literal: true

module Facturear
  # Códigos de ARCA para `invoiceType`.
  module InvoiceType
    FACTURA_A = 1
    NOTA_DEBITO_A = 2
    NOTA_CREDITO_A = 3
    FACTURA_B = 6
    NOTA_DEBITO_B = 7
    NOTA_CREDITO_B = 8
    FACTURA_C = 11
    NOTA_DEBITO_C = 12
    NOTA_CREDITO_C = 13
    FACTURA_E = 19
    NOTA_DEBITO_E = 20
    NOTA_CREDITO_E = 21
  end

  # Códigos de ARCA para `docTipo`.
  module DocType
    CUIT = 80
    CUIL = 86
    DNI = 96
    CONSUMIDOR_FINAL = 99
  end

  # Códigos de ARCA para `iva[].id`.
  module IvaRate
    IVA_0 = 3
    IVA_10_5 = 4
    IVA_21 = 5
    IVA_27 = 6
    IVA_5 = 8
    IVA_2_5 = 9
  end
end
