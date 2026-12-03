Code.require_file("support.exs", __DIR__)

defmodule ExtFit.Perf.SupportTest do
  use ExUnit.Case, async: true

  alias ExtFit.Perf.Support
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Types.FieldData

  describe "first_difference/2" do
    test "is nil for strictly equal results" do
      assert Support.first_difference({:ok, [1, 2.0]}, {:ok, [1, 2.0]}) == nil
    end

    test "treats 1.0 and 1 as different" do
      assert Support.first_difference({:ok, [1, 2.0]}, {:ok, [1, 2]}) === {1, 2.0, 2}
    end

    # `-0.0 === 0.0` is true before OTP 27
    if String.to_integer(System.otp_release()) < 27 do
      @tag skip: "needs OTP 27+, where -0.0 and 0.0 are different terms"
    end

    test "treats -0.0 and 0.0 as different" do
      assert Support.first_difference({:ok, [-0.0]}, {:ok, [0.0]}) === {0, -0.0, 0.0}
    end

    test "reports a missing record when one side is shorter" do
      assert {2, :missing, :c} = Support.first_difference({:ok, [:a, :b]}, {:ok, [:a, :b, :c]})
    end

    test "compares the records of an error result before its message" do
      old = {:error, "bad", [:a, :b], <<1>>}

      assert {1, :b, :x} = Support.first_difference(old, {:error, "bad", [:a, :x], <<1>>})
    end

    test "reports a differing error message or rest with no record index" do
      old = {:error, "bad", [:a], <<1>>}

      assert {:meta, {:error, "bad", <<1>>}, {:error, "worse", <<1>>}} =
               Support.first_difference(old, {:error, "worse", [:a], <<1>>})
    end

    test "reports ok versus error as a meta difference" do
      assert {:meta, :ok, {:error, "bad", <<>>}} = Support.first_difference({:ok, []}, {:error, "bad", [], <<>>})
    end
  end

  describe "median/1" do
    test "is the middle value for an odd count" do
      assert Support.median([5, 1, 3]) == 3
    end

    test "is the rounded mean of the middle pair for an even count" do
      assert Support.median([4, 1, 3, 2]) == 3
    end
  end

  describe "parse_args/2" do
    test "drops a leading separator and splits positional arguments from switches" do
      argv = ["--", "tmp/x", "--only", "A*", "--runs", "2"]

      assert {[only: "A*", runs: 2], ["tmp/x"]} = Support.parse_args(argv, only: :string, runs: :integer)
    end

    test "fails on an unknown switch" do
      assert_raise ArgumentError, ~r/--nope/, fn -> Support.parse_args(["--nope"], only: :string) end
    end
  end

  describe "fixtures/1" do
    test "lists the .fit files matching the glob" do
      assert ["Activity.fit"] = "Activity*" |> Support.fixtures() |> Enum.map(&Path.basename/1)
    end

    test "matches at any depth, so the invalid fixtures are part of the default glob" do
      paths = Support.fixtures("*")

      assert Enum.any?(paths, &String.ends_with?(&1, "/files/Activity.fit"))
      assert Enum.any?(paths, &String.ends_with?(&1, "/files/invalid/activity-filecrc.fit"))
    end

    test "selects the invalid fixtures with a directory glob" do
      names = "invalid/*" |> Support.fixtures() |> Enum.map(&Support.name/1)

      assert names != []
      assert Enum.all?(names, &String.starts_with?(&1, "invalid__"))
    end

    test "raises when nothing matches" do
      assert_raise ArgumentError, ~r/no fixtures/, fn -> Support.fixtures("nothing-like-this*") end
    end
  end

  describe "name/1" do
    test "is the file name without extension for a top-level fixture" do
      assert "Activity" = "Activity*" |> Support.fixtures() |> hd() |> Support.name()
    end

    test "includes the directory for a nested fixture" do
      assert "invalid__activity-filecrc" = "invalid/activity-filecrc*" |> Support.fixtures() |> hd() |> Support.name()
    end

    test "is unique across all fixtures" do
      names = "*" |> Support.fixtures() |> Enum.map(&Support.name/1)

      assert names == Enum.uniq(names)
    end
  end

  describe "decode/2" do
    test "returns the decode result" do
      binary = "Activity*" |> Support.fixtures() |> hd() |> File.read!()

      assert {:ok, [_ | _]} = Support.decode(binary, [])
    end

    test "returns a plain term for a decode that raises" do
      # A developer field definition that names a developer data index nothing declared.
      body = <<0x60, 0, 0, 0::16, 0, 1, 0, 1, 0>>
      binary = <<12, 16, 0::16, byte_size(body)::little-32, ".FIT">> <> body

      assert {:raised, BadMapError, message} = Support.decode(binary, [])
      assert is_binary(message)
      assert Support.decode(binary, []) === Support.decode(binary, [])
    end
  end

  describe "first_difference/2 with a raised decode" do
    test "is nil when both sides raised the same way" do
      assert Support.first_difference({:raised, MatchError, "x"}, {:raised, MatchError, "x"}) == nil
    end

    test "reports a raise against a result as a meta difference" do
      raised = {:raised, MatchError, "x"}

      assert {:meta, ^raised, {:ok, [:a]}} = Support.first_difference(raised, {:ok, [:a]})
      assert {:meta, {:ok, [:a]}, ^raised} = Support.first_difference({:ok, [:a]}, raised)
    end

    test "reports a different message as a meta difference" do
      assert {:meta, {:raised, MatchError, "x"}, {:raised, MatchError, "y"}} =
               Support.first_difference({:raised, MatchError, "x"}, {:raised, MatchError, "y"})
    end
  end

  describe "first_difference/2 with an unknown shape" do
    test "is a meta difference instead of a crash" do
      assert {:meta, :a, :b} = Support.first_difference(:a, :b)
    end
  end

  describe "changes/2" do
    test "keeps only the keys that differ, including keys hidden from inspect" do
      old = %FitData{local_mesg_num: 1, fields: [], __chunk__: %ExtFit.Chunk{index: 1}}
      new = %FitData{local_mesg_num: 2, fields: [], __chunk__: %ExtFit.Chunk{index: 2}}

      assert {%{local_mesg_num: 1, __chunk__: %{index: 1}}, %{local_mesg_num: 2, __chunk__: %{index: 2}}} =
               Support.changes(old, new)
    end

    test "reports a differing nested definition" do
      assert {%{def_mesg: :a}, %{def_mesg: :b}} = Support.changes(%FitData{def_mesg: :a}, %FitData{def_mesg: :b})
    end

    test "returns the terms themselves when they are not both maps" do
      assert {:missing, %FitData{}} = Support.changes(:missing, %FitData{})
    end
  end

  describe "positive!/2" do
    test "returns a positive integer" do
      assert Support.positive!(1, "--runs") == 1
    end

    test "raises naming the switch for zero or a negative number" do
      assert_raise ArgumentError, ~r/--runs must be at least 1, got 0/, fn -> Support.positive!(0, "--runs") end
      assert_raise ArgumentError, ~r/--runs/, fn -> Support.positive!(-3, "--runs") end
    end
  end

  describe "no_positional!/2" do
    test "accepts no positional arguments" do
      assert Support.no_positional!([], "usage: x") == :ok
    end

    test "raises with the arguments and the usage" do
      assert_raise ArgumentError, ~r/unexpected arguments: stray more\nusage: x/, fn ->
        Support.no_positional!(["stray", "more"], "usage: x")
      end
    end
  end

  describe "save_term!/2" do
    @tag :tmp_dir
    test "creates the parent directory and writes a readable term", %{tmp_dir: dir} do
      file = Path.join([dir, "nested", "deeper", "out.etf"])

      assert Support.save_term!(file, %{a: 1.0}) == :ok
      assert file |> File.read!() |> :erlang.binary_to_term() === %{a: 1.0}
    end
  end

  describe "first_difference/2 with a shorter new side" do
    test "reports the missing new record" do
      assert {1, :b, :missing} = Support.first_difference({:ok, [:a, :b]}, {:ok, [:a]})
    end
  end

  describe "option_sets/0" do
    test "decode Activity.fit to pairwise different output" do
      binary = "Activity.fit" |> Support.fixtures() |> hd() |> File.read!()
      results = for {set, opts} <- Support.option_sets(), do: {set, Support.decode(binary, opts)}

      for {{set, result}, index} <- Enum.with_index(results),
          {other_set, other_result} <- Enum.drop(results, index + 1) do
        refute result === other_result, "#{set} and #{other_set} decode identically"
      end
    end
  end

  describe "check_snapshot/3 and verdict/1" do
    setup do
      fixture = "Activity.fit" |> Support.fixtures() |> hd()
      [fixture: fixture, binary: File.read!(fixture)]
    end

    defp write_snapshot!(file, term), do: File.write!(file, :erlang.term_to_binary(term, [:compressed]))

    @tag :tmp_dir
    test "is :ok for a snapshot of the same decode", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      snapshot = Path.join(dir, "default.etf")
      write_snapshot!(snapshot, Support.decode(binary, []))

      assert Support.check_snapshot(snapshot, fixture, []) == :ok
      assert Support.verdict([:ok, Support.check_snapshot(snapshot, fixture, [])]) == {2, 0}
    end

    @tag :tmp_dir
    test "decodes with the given options, for every option set", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      for {set, opts} <- Support.option_sets() do
        snapshot = Path.join(dir, "#{set}.etf")
        write_snapshot!(snapshot, Support.decode(binary, opts))

        assert Support.check_snapshot(snapshot, fixture, opts) == :ok, "#{set} does not round trip"
      end
    end

    @tag :tmp_dir
    test "is :missing, counted as failed, without a snapshot file", %{tmp_dir: dir, fixture: fixture} do
      missing = Support.check_snapshot(Path.join(dir, "absent.etf"), fixture, [])

      assert missing == :missing
      assert Support.verdict([:ok, missing]) == {1, 1}
    end

    @tag :tmp_dir
    test "is a counted mismatch for another option set's snapshot", %{tmp_dir: dir, fixture: fixture, binary: binary} do
      snapshot = Path.join(dir, "default.etf")
      write_snapshot!(snapshot, Support.decode(binary, expand_components: false))

      mismatch = Support.check_snapshot(snapshot, fixture, [])

      assert {:mismatch, {index, _old, _new}} = mismatch
      assert is_integer(index)
      assert Support.verdict([:ok, mismatch]) == {1, 1}
    end
  end

  describe "field_difference/2" do
    defp record(fields), do: %FitData{def_mesg: %{big: :definition}, fields: fields}

    test "is nil for records that are not both FitData" do
      assert Support.field_difference(:a, :b) == nil
      assert Support.field_difference(record([]), :b) == nil
    end

    test "is nil when the fields are equal" do
      assert Support.field_difference(record([%FieldData{value: 1}]), record([%FieldData{value: 1}])) == nil
    end

    test "reports the first differing field index with only the differing keys" do
      same = %FieldData{value: 5, field: %{name: :cadence}}
      old = record([same, %FieldData{value: 1.0, raw_value: 10, field: %{name: :speed}}])
      new = record([same, %FieldData{value: 1, raw_value: 10, field: %{name: :speed}}])

      assert {1, :speed, %{value: 1.0}, %{value: 1}} === Support.field_difference(old, new)
    end

    test "has a nil name for a field without a definition" do
      assert {0, nil, %{value: 1}, %{value: 2}} =
               Support.field_difference(record([%FieldData{value: 1}]), record([%FieldData{value: 2}]))
    end

    test "reports a missing field when one side has fewer fields" do
      field = %FieldData{value: 1, field: %{name: :speed}}

      assert {1, :speed, :missing, ^field} = Support.field_difference(record([field]), record([field, field]))
      assert {1, :speed, ^field, :missing} = Support.field_difference(record([field, field]), record([field]))
    end
  end

  describe "differences/2" do
    defp field(name, raw, value), do: %FieldData{field: %{name: name}, raw_value: raw, value: value}

    defp message(fields, name \\ :record, num \\ 20) do
      %FitData{def_mesg: %{mesg_type: %{name: name}, global_mesg_num: num}, fields: fields}
    end

    test "is empty for equal results" do
      assert Support.differences({:ok, [message([field(:speed, 1, 1.0)])]}, {:ok, [message([field(:speed, 1, 1.0)])]}) ==
               []
    end

    test "lists each differing field by position as {name, raw_value, value, units, value_label}, labelled message.field" do
      same = field(:cadence, 5, 5)
      old = {:ok, [message([same]), message([same, field(:speed, 10, 1.0), field(:power, 2, 2)])]}
      new = {:ok, [message([same]), message([same, field(:speed, 10, 1), field(:power, 3, 2)])]}

      assert [
               {1, "record.speed", {:speed, 10, 1.0, nil, nil}, {:speed, 10, 1, nil, nil}},
               {1, "record.power", {:power, 2, 2, nil, nil}, {:power, 3, 2, nil, nil}}
             ] === Support.differences(old, new)
    end

    test "lists a field that differs only in its units or value label" do
      speed = field(:speed, 1, 1)
      old = {:ok, [message([%{speed | units: "m"}, %{speed | value_label: "a"}])]}
      new = {:ok, [message([%{speed | units: "km"}, %{speed | value_label: "b"}])]}

      assert [
               {0, "record.speed", {:speed, 1, 1, "m", nil}, {:speed, 1, 1, "km", nil}},
               {0, "record.speed", {:speed, 1, 1, nil, "a"}, {:speed, 1, 1, nil, "b"}}
             ] === Support.differences(old, new)
    end

    test "names a field without a profile definition by its number" do
      unknown = %FieldData{field_def: %ExtFit.Types.FieldDefinition{num: 7}, raw_value: 1, value: 1}

      assert [{0, "record.unknown_7", {"unknown_7", 1, 1, nil, nil}, {"unknown_7", 2, 1, nil, nil}}] =
               Support.differences({:ok, [message([unknown])]}, {:ok, [message([%{unknown | raw_value: 2}])]})
    end

    test "labels records of an unknown message with its number" do
      old = %FitData{def_mesg: %{mesg_type: nil, global_mesg_num: 99}, fields: [field(:a, 1, 1)]}
      new = %{old | fields: [field(:a, 2, 2)]}

      assert [{0, "unknown_99.a", _old, _new}] = Support.differences({:ok, [old]}, {:ok, [new]})
    end

    test "reports a field one side lacks as :missing" do
      speed = field(:speed, 1, 1)

      assert [{0, "record.speed", :missing, {:speed, 1, 1, nil, nil}}] =
               Support.differences({:ok, [message([speed])]}, {:ok, [message([speed, speed])]})

      assert [{0, "record.speed", {:speed, 1, 1, nil, nil}, :missing}] =
               Support.differences({:ok, [message([speed, speed])]}, {:ok, [message([speed])]})
    end

    test "reports a record count difference and still compares the shared records" do
      assert [{nil, "(record count)", 2, 1}, {0, "record.a", {:a, 1, 1, nil, nil}, {:a, 2, 2, nil, nil}}] =
               Support.differences(
                 {:ok, [message([field(:a, 1, 1)]), message([])]},
                 {:ok, [message([field(:a, 2, 2)])]}
               )
    end

    test "reports the record keys outside the fields that differ, including __chunk__" do
      old = {:ok, [%{message([]) | __chunk__: :a, local_mesg_num: 1}]}
      new = {:ok, [%{message([]) | __chunk__: :b, local_mesg_num: 1}]}

      assert [{0, "(__chunk__)", :a, :b}] = Support.differences(old, new)
    end

    test "reports a changed definition message number" do
      old = {:ok, [message([])]}
      new = {:ok, [message([], :record, 21)]}

      assert [{0, "(def_mesg.global_mesg_num)", 20, 21}] = Support.differences(old, new)
    end

    test "reports a changed struct type" do
      old = {:ok, [%FitData{}]}
      new = {:ok, [%FitDefinition{}]}

      assert Support.differences(old, new) == [{0, "(__struct__)", FitData, FitDefinition}]
    end

    test "reports a definition message that differs beyond its number as one line" do
      old = {:ok, [message([])]}
      new = {:ok, [%{message([]) | def_mesg: %{mesg_type: %{name: :lap}, global_mesg_num: 20}}]}

      assert [{0, "(def_mesg)", %{mesg_type: %{name: :record}}, %{mesg_type: %{name: :lap}}}] =
               Support.differences(old, new)
    end

    test "lists a field that differs only outside name, raw value, value, units and label" do
      old = message([%{field(:speed, 1, 1) | parent_field: :a}])
      new = message([%{field(:speed, 1, 1) | parent_field: :b}])

      assert [{0, "record.speed (other keys)", %{parent_field: :a}, %{parent_field: :b}}] =
               Support.differences({:ok, [old]}, {:ok, [new]})
    end

    test "reports a definition message only one side has as a whole" do
      old = message([])
      new = %FitDefinition{}

      assert {0, "(def_mesg)", old.def_mesg, nil} in Support.differences({:ok, [old]}, {:ok, [new]})
    end

    test "reports records that are not maps as a whole" do
      assert [{1, "(record)", :a, :b}] = Support.differences({:ok, [:x, :a]}, {:ok, [:x, :b]})
    end

    test "reports a changed status, error message or undecoded rest, together with record differences" do
      old = {:ok, [message([field(:a, 1, 1)])]}
      new = {:error, "bad", [message([field(:a, 2, 2)])], <<1>>}

      assert [{nil, "(result)", :ok, {:error, "bad", <<1>>}}, {0, "record.a", _old, _new}] =
               Support.differences(old, new)
    end

    test "reports a raise or an unknown result shape as one difference" do
      raised = {:raised, MatchError, "x"}

      assert [{nil, "(result)", ^raised, {:ok, []}}] = Support.differences(raised, {:ok, []})
      assert [{nil, "(result)", :a, :b}] = Support.differences(:a, :b)
    end
  end

  describe "summary/1" do
    test "counts differences per label, most frequent first, then by label" do
      differences = [{0, "record.b", 1, 2}, {1, "record.a", 1, 2}, {1, "record.b", 1, 2}, {2, "lap.z", 1, 2}]

      assert Support.summary(differences) == [{"record.b", 2}, {"lap.z", 1}, {"record.a", 1}]
    end

    test "is empty without differences" do
      assert Support.summary([]) == []
    end
  end

  describe "format_difference/2" do
    test "joins file, record index, label and old -> new" do
      assert Support.format_difference("Activity.default", {3, "record.speed", {:speed, 1, 1.0}, {:speed, 1, 1}}) ==
               "Activity.default  3  record.speed  {:speed, 1, 1.0} -> {:speed, 1, 1}"
    end

    test "prints - for a difference outside the records" do
      assert Support.format_difference("a.default", {nil, "(record count)", 2, 1}) ==
               "a.default  -  (record count)  2 -> 1"
    end

    test "bounds long values" do
      line = Support.format_difference("a.default", {0, "record.a", Enum.to_list(1..1000), :x})

      assert line =~ "..."
      assert String.length(line) < 400
    end

    test "bounds deeply nested values" do
      nested = Enum.reduce(1..30, :leaf, fn _, acc -> %{a: acc, b: String.duplicate("x", 40)} end)
      line = Support.format_difference("a.default", {0, "(field_defs)", nested, :x})

      assert String.length(line) < 800
    end
  end

  describe "read_snapshot!/1" do
    @tag :tmp_dir
    test "reads back a recorded term", %{tmp_dir: dir} do
      file = Path.join(dir, "a.etf")
      File.write!(file, :erlang.term_to_binary({:ok, [1.0]}, [:compressed]))

      assert Support.read_snapshot!(file) === {:ok, [1.0]}
    end

    @tag :tmp_dir
    test "raises naming the file when it is missing", %{tmp_dir: dir} do
      file = Path.join(dir, "absent.etf")

      assert_raise File.Error, ~r/absent\.etf/, fn -> Support.read_snapshot!(file) end
    end
  end

  describe "show/1" do
    test "summarises decode results by their record count" do
      assert Support.show({:ok, [1, 2]}) == "{:ok, 2 records}"
      assert Support.show({:error, "bad", [1], <<1>>}) == "{:error, \"bad\", 1 records, <<1>>}"
    end

    test "bounds any other term" do
      assert Support.show(Enum.to_list(1..1000)) =~ "..."
    end
  end
end
