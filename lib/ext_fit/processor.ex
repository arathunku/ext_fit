defmodule ExtFit.Processor do
  @moduledoc """
  Defines behaviour for processing records and field data.

  `ExtFit.Encode` writes processed records back to a FIT binary. A processor may change `:value`,
  `:units` and `:value_label` of a field, but must leave the definitions, `:raw_value`, `:bytes`,
  `:field_def` and the order of the fields untouched, otherwise `ExtFit.Encode.encode/2` returns
  `:definition_mismatch` or `:stale_field_bytes`.
  """

  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Types.FieldData

  @doc """
  Called for each record.
  """
  @type fit_record :: FitData.t() | FitDefinition.t()
  @callback process_record(arg :: fit_record) :: fit_record

  @doc """
  Called for each field data.
  """
  @type field_data :: FieldData.t()
  @callback process_field_data(arg :: field_data) :: field_data
end
