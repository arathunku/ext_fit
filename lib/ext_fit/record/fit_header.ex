defmodule ExtFit.Record.FitHeader do
  @moduledoc """
  File header record: `:header_size`, `:type_frame` (the 4 raw bytes, `".FIT"` in a valid
  file), `:proto_ver`, `:profile_ver`, `:body_size` and `:crc`, an `ExtFit.Record.FitCrc` whose
  `:matched` tells whether it equals the CRC of the first 12 header bytes, or `nil` for a 12-byte
  header or a zero header CRC (zero means it was not computed, so it is not verified). `:extra`
  holds the header bytes past the 14th (`<<>>` for a 12 or 14-byte header).
  """
  @derive {Inspect, except: ~w(extra __chunk__)a}
  defstruct header_size: 0,
            type_frame: nil,
            proto_ver: 0,
            profile_ver: 0,
            body_size: 0,
            crc: nil,
            extra: <<>>,
            __chunk__: nil

  @type t() :: %__MODULE__{
          header_size: non_neg_integer(),
          type_frame: binary(),
          proto_ver: non_neg_integer(),
          profile_ver: non_neg_integer(),
          body_size: non_neg_integer(),
          crc: nil | ExtFit.Record.FitCrc.t(),
          extra: binary(),
          __chunk__: ExtFit.Chunk.t()
        }
end
