defmodule ExtFit.Record.FitData do
  @moduledoc """
  A data message. `:def_mesg` is the `ExtFit.Record.FitDefinition` it was decoded
  with, `:fields` a list of `ExtFit.Types.FieldData`, `:local_mesg_num` its local
  message slot, `:is_developer_data` the reserved developer-data bit of the
  record header (normally `false`; developer fields come from `def_mesg.dev_field_defs`). `:time_offset` is always `nil`: a compressed-header timestamp appears
  as the first `:timestamp` field instead.
  """
  @header ~w(is_developer_data local_mesg_num time_offset)a
  @payload ~w(def_mesg fields)a

  @derive {Inspect, except: ~w(__chunk__)a}
  defstruct @header ++ @payload ++ ~w(__chunk__)a

  @type t() :: %__MODULE__{
          def_mesg: nil | struct(),
          fields: list(ExtFit.Types.FieldData.t()),
          is_developer_data: boolean(),
          local_mesg_num: non_neg_integer(),
          time_offset: nil | non_neg_integer(),
          __chunk__: ExtFit.Chunk.t()
        }
end
