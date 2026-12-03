defmodule ExtFit.Processor.DebugProcessorTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias ExtFit.Decode

  test "logs each record at debug level" do
    data = File.read!(Path.expand("../../support/files/Activity.fit", __DIR__))

    log =
      capture_log([level: :debug], fn ->
        Decode.decode!(data, processors: [ExtFit.Processor.DebugProcessor])
      end)

    assert log =~ "[debug] Record: "
  end
end
