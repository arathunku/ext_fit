defmodule ExtFit.Processor.DebugProcessor do
  @moduledoc """
  Logs each definition and data record at `:debug` level. Helpful for debugging. Disabled by default.

  The `:processors` option replaces the default list, so keep the defaults when enabling it:

      ExtFit.Decode.decode(data,
        processors: [
          ExtFit.Processor.DefaultProcessor,
          ExtFit.Processor.StandardUnitsProcessor,
          ExtFit.Processor.DebugProcessor
        ]
      )
  """

  @behaviour ExtFit.Processor

  alias ExtFit.Types.FieldData

  require Logger

  @inspect_opts [width: :infinity, limit: :infinity, charlists: :as_lists]

  def process_record(record) do
    Logger.debug(fn -> "Record: #{inspect(record, @inspect_opts)}" end)

    record
  end

  def process_field_data(%FieldData{} = fd), do: fd
end
