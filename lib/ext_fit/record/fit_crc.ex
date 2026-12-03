defmodule ExtFit.Record.FitCrc do
  @moduledoc """
  CRC record. `:crc` is the value read from the file, `nil` if the file stores
  `0x0000`. The decoder does not verify it, so `:matched` is always `nil`.
  """
  @derive {Inspect, except: ~w(__chunk__)a}
  defstruct crc: 0, matched: nil, __chunk__: nil

  @type t() :: %__MODULE__{
          crc: nil | non_neg_integer(),
          matched: nil | boolean(),
          __chunk__: nil | ExtFit.Chunk.t()
        }
end
