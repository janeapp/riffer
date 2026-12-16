# frozen_string_literal: true

D = Steep::Diagnostic

# RBS 4.2.0 re-validates every declaration of a module each time its type
# params are read, which is quadratic in how often a module is reopened. The
# bundle's gem signatures reopen namespaces often enough that skipping repeat
# validation more than halves `steep check`. Fixed upstream in
# ruby/rbs a5458a83; delete this once the bundle has an RBS release newer
# than 4.2.
if RBS::Environment::ModuleEntry.instance_method(:validate_type_params).owner == RBS::Environment::ModuleEntry
  validate_once = Module.new do
    def validate_type_params
      return if @validated_decl_count == context_decls.size

      super
      @validated_decl_count = context_decls.size
    end
  end
  RBS::Environment::ModuleEntry.prepend(validate_once)
  RBS::Environment::ClassEntry.prepend(validate_once)
end

target :riffer do
  signature "riffer-core/sig/generated"
  signature "riffer-core/sig/manual"
  signature "riffer-core/sig/_private"

  check "riffer-core/lib"

  configure_code_diagnostics(D::Ruby.all_error)
end

target :riffer_evals do
  signature "riffer-core/sig/generated"
  signature "riffer-core/sig/manual"
  signature "riffer-core/sig/_private"
  signature "riffer-evals/sig/generated"
  signature "riffer-evals/sig/manual"

  check "riffer-evals/lib"

  configure_code_diagnostics(D::Ruby.all_error)
end
