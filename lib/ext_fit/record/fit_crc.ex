defmodule ExtFit.Record.FitCrc do
  @moduledoc """
  CRC record. `:crc` is the value read from the file, `nil` if the file stores
  `0x0000`. `:matched` is `true` when it equals the CRC computed by `ExtFit.CRC` over the
  preceding bytes of the FIT file (the header for a header CRC, header and records for the
  trailing CRC), `false` when it differs, and `nil` when the decoder was told not to verify
  (`verify_crc: false`). A stored `0x0000` is verified too, so the trailing record is `false`
  unless the data really has that CRC.
  """
  @derive {Inspect, except: ~w(__chunk__)a}
  defstruct crc: 0, matched: nil, __chunk__: nil

  @type t() :: %__MODULE__{
          crc: nil | non_neg_integer(),
          matched: nil | boolean(),
          __chunk__: nil | ExtFit.Chunk.t()
        }
end
