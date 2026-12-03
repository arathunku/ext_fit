defmodule ExtFit.Record.FitDefinition do
  @moduledoc """
  A definition message describing the layout of the data messages that follow.
  `:mesg_type` is the profile message (`nil` if unknown), `:global_mesg_num` its
  number from the file (set even when `:mesg_type` is `nil`), `:field_defs` and
  `:dev_field_defs` the field layouts, `:endian` the byte order and
  `:is_developer_data` whether developer fields are defined. `:reserved_bits` is
  bit 4 of the record header (`0` or `0x10`). `:time_offset` is always `nil`.
  """
  @header ~w(local_mesg_num time_offset)a ++ [is_developer_data: false, reserved_bits: 0]
  @payload ~w(mesg_type global_mesg_num endian field_defs dev_field_defs)a

  @derive {Inspect, except: ~w(reserved_bits __chunk__)a}
  defstruct @header ++ @payload ++ ~w(__chunk__)a

  @type t() :: %__MODULE__{
          mesg_type: nil | map(),
          global_mesg_num: nil | non_neg_integer(),
          field_defs: list(ExtFit.Types.FieldDefinition.t()),
          dev_field_defs: list(ExtFit.Types.DevFieldDefinition.t()),
          endian: :little | :big,
          is_developer_data: boolean(),
          local_mesg_num: non_neg_integer(),
          time_offset: nil | non_neg_integer(),
          reserved_bits: 0 | 0x10,
          __chunk__: ExtFit.Chunk.t()
        }
end
