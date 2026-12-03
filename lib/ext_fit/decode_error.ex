defmodule ExtFit.DecodeError do
  @moduledoc """
  Raised by `ExtFit.Decode.stream/2` when the input cannot be decoded further.

    - `:reason` - the reason `ExtFit.Decode.decode/2` returns in its error tuple, or the CRC check
      that failed before the file was read (`"Header CRC mismatch"`, `"File CRC mismatch"`)
    - `:rest` - the undecoded bytes, from the start of the record (or file) that failed through the
      end of the input
  """

  defexception [:reason, :rest]

  @type t :: %__MODULE__{reason: String.t(), rest: binary()}

  @impl true
  def message(%__MODULE__{reason: reason, rest: rest}), do: "#{reason} (#{byte_size(rest)} bytes left)"
end
