defmodule ExtFit.DecodeError do
  @moduledoc """
  Raised by `ExtFit.Decode.stream/2` when the input cannot be decoded further.

    - `:reason` - the reason `ExtFit.Decode.decode/2` returns in its error tuple, or the CRC check
      that failed. A `"Header CRC mismatch"` is raised before the file's records in both kinds of
      stream. A `"File CRC mismatch"` is raised before the file's records for a binary, and after them
      for a stream of chunks
    - `:rest` - the undecoded bytes, from the start of the record (or file) that failed through the
      end of the input. For a file CRC mismatch of a stream of chunks, from the CRC bytes. A stream of
      chunks without `drain_on_error: true` stops at the bytes it has read
  """

  defexception [:reason, :rest]

  @type t :: %__MODULE__{reason: String.t(), rest: binary()}

  @impl true
  def message(%__MODULE__{reason: reason, rest: rest}), do: "#{reason} (#{byte_size(rest)} bytes left)"
end
