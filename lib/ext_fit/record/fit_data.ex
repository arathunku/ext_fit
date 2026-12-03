defmodule ExtFit.Record.FitData do
  @moduledoc """
  A data message. `:def_mesg` is the `ExtFit.Record.FitDefinition` it was decoded
  with, `:fields` a list of `ExtFit.Types.FieldData`, `:local_mesg_num` its local
  message slot, `:is_developer_data` the developer-data bit of the record header
  (normally `false`; developer fields come from `def_mesg.dev_field_defs`).
  `:time_offset` is the 5-bit time offset of a compressed record header, `nil` for a
  normal one; the compressed timestamp also appears as the first `:timestamp` field.
  `:reserved_bits` is bit 4 of a normal record header (`0` or `0x10`), always `0` for a
  compressed one.
  """
  @header ~w(local_mesg_num time_offset)a ++ [is_developer_data: false, reserved_bits: 0]
  @payload ~w(def_mesg fields)a

  @derive {Inspect, except: ~w(reserved_bits __chunk__)a}
  defstruct @header ++ @payload ++ ~w(__chunk__)a

  @type t() :: %__MODULE__{
          def_mesg: nil | struct(),
          fields: list(ExtFit.Types.FieldData.t()),
          is_developer_data: boolean(),
          local_mesg_num: non_neg_integer(),
          time_offset: nil | non_neg_integer(),
          reserved_bits: 0 | 0x10,
          __chunk__: ExtFit.Chunk.t()
        }
end
