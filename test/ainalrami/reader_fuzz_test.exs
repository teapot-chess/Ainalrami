defmodule Ainalrami.ReaderFuzzTest do
  @moduledoc """
  Damaged files. Whatever is done to a TRF, the reader either reads it or
  refuses it with a `ValidationError`, quickly and in little memory, and
  what it read the writer can write.

  Changed characters alone hardly ever make a long range of numbers, which
  is how 0.61.1 let `XXO bye-want 1@1-999999999` through, so ranges are one
  of the mutations. The files are the same on every run.
  """
  use ExUnit.Case, async: true

  alias Ainalrami.Trf

  @files 4_000
  @workers 4

  @lines [
    "XXO bye-want 1@1-3",
    "XXO soft-pairs 1 2 @1-2",
    "XXP 1 2",
    "XXA 1  1.0  0.5",
    "XXG 1 2",
    "250        1.0   1   2    1    2",
    "250  1.0         1   2    1    2",
    "260   1   2    1    2",
    "240 F   1    1    2",
    "330 +-  1    1    2",
    "299 1 1 2 1.0 0.0",
    "310   1 Team",
    "300   1   1   2    1",
    "352 WBWB",
    "362 TW 2.0",
    "132"
  ]

  @numbers ~w(0 -1 99 999 1000 9999 99999 999999999)

  test "a damaged file is read or refused, never a crash, a wait or a gigabyte" do
    texts =
      for path <- Enum.sort(Path.wildcard("test/fixtures/**/*.trf")),
          File.stat!(path).size < 40_000,
          do: {Path.basename(path), File.read!(path)}

    results =
      1..@workers
      |> Task.async_stream(&read_some(&1, texts), timeout: 120_000)
      |> Enum.flat_map(fn {:ok, results} -> results end)

    assert for(
             {name, seed, trouble} <- results,
             trouble not in [:read, :refused],
             do: {name, seed, trouble}
           ) == []

    # Neither answer is the only one the test ever sees.
    assert Enum.count(results, &(elem(&1, 2) == :read)) > div(@files, 10)
    assert Enum.count(results, &(elem(&1, 2) == :refused)) > div(@files, 10)
  end

  defp read_some(worker, texts) do
    for n <- 1..div(@files, @workers) do
      seed = {1222, worker, n}
      :rand.seed(:exsss, seed)
      {name, text} = Enum.random(texts)
      damaged = Enum.reduce(1..:rand.uniform(4), text, fn _, text -> damage(text) end)
      {name, seed, guarded(damaged)}
    end
  end

  defp damage(""), do: " "

  defp damage(text) do
    at = :rand.uniform(byte_size(text)) - 1
    <<before::binary-size(^at), byte, rest::binary>> = text
    lines = String.split(text, "\n")
    line = :rand.uniform(length(lines)) - 1

    case :rand.uniform(8) do
      1 ->
        before <> <<Enum.random(~c" 0123456789-+=WBHFUZ.,@\t\r\n\0é")::utf8>> <> rest

      2 ->
        before

      3 ->
        before <>
          String.duplicate(Enum.random(["9", " ", "-"]), :rand.uniform(4)) <> <<byte>> <> rest

      4 ->
        lines |> List.delete_at(line) |> Enum.join("\n")

      5 ->
        lines |> List.insert_at(line, Enum.random(lines)) |> Enum.join("\n")

      6 ->
        lines |> List.insert_at(line, Enum.random(@lines)) |> Enum.join("\n")

      7 ->
        lines |> List.insert_at(line, range_line()) |> Enum.join("\n")

      8 ->
        lines
        |> List.update_at(
          line,
          &String.replace(&1, ~r/\d+/, fn _ -> Enum.random(@numbers) end, global: false)
        )
        |> Enum.join("\n")
    end
  end

  defp range_line do
    n = fn -> Enum.random(@numbers) end
    pad = &String.pad_leading(String.slice(&1, 0, &2), &2)

    case :rand.uniform(3) do
      1 ->
        "XXO bye-#{Enum.random(~w(want avoid-soft exclude))} 1@1-#{n.()}+#{n.()}"

      2 ->
        "250 " <>
          pad.(Enum.random(["", "1.0"]), 5) <>
          pad.("1.0", 5) <> pad.("1", 4) <> pad.(n.(), 4) <> pad.("1", 5) <> pad.(n.(), 5)

      3 ->
        "260 " <> pad.("1", 3) <> " " <> pad.(n.(), 3) <> "    1    2"
    end
  end

  # In a process of its own, killed at 400 MB.
  defp guarded(text) do
    me = self()

    {pid, ref} =
      :erlang.spawn_opt(fn -> send(me, {self(), answer(text)}) end, [
        :monitor,
        max_heap_size: %{size: 50_000_000, kill: true, error_logger: false}
      ])

    receive do
      {^pid, answer} ->
        Process.demonitor(ref, [:flush])
        answer

      {:DOWN, ^ref, _, _, reason} ->
        {:died, reason}
    after
      10_000 ->
        Process.demonitor(ref, [:flush])
        Process.exit(pid, :kill)
        :over_10_seconds
    end
  end

  defp answer(text) do
    parsed = Trf.parse(text)

    try do
      Trf.serialize(parsed)
      :read
    rescue
      Trf.ValidationError -> :read
      e -> {:writer, e.__struct__, Exception.message(e)}
    end
  rescue
    Trf.ValidationError -> :refused
    e -> {:reader, e.__struct__, Exception.message(e)}
  end
end
