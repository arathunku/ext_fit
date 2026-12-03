defmodule ExtFit.Record.FitHeader do
  @moduledoc """
  File header record: `:header_size`, `:type_frame` (`".FIT"`), `:proto_ver`,
  `:profile_ver`, `:body_size` and `:crc`, an `ExtFit.Record.FitCrc`, or `nil`
  for a 12-byte header or a zero header CRC.
  """
  @derive {Inspect, except: ~w(__chunk__)a}
  defstruct header_size: 0,
            type_frame: nil,
            proto_ver: 0,
            profile_ver: 0,
            body_size: 0,
            crc: nil,
            __chunk__: nil

  @type t() :: %__MODULE__{
          header_size: non_neg_integer(),
          type_frame: bitstring(),
          proto_ver: non_neg_integer(),
          profile_ver: non_neg_integer(),
          body_size: non_neg_integer(),
          crc: nil | ExtFit.Record.FitCrc.t(),
          __chunk__: ExtFit.Chunk.t()
        }
end
