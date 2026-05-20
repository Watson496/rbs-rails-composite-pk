D = Steep::Diagnostic

target :app do
  signature "sig"
  check "app/models/order_item.rb"

  library "forwardable"

  configure_code_diagnostics(D::Ruby.default)
end
