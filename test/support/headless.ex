defmodule Effectorio.TestHeadless do
  @moduledoc false
  @scenario "effectorio-native-tests/integration"
  @token "effectorio-native-tests/v1"

  # Preparation has no process/network effects. Everything writable is created in
  # a new exclusive directory; neither the playing save nor installed mods are used.
  def prepare(project, binary) do
    project = Path.expand(project)
    binary = Path.expand(binary)
    data = Path.expand("../../data", Path.dirname(binary))

    unless File.regular?(binary) and File.dir?(Path.join(data, "quality")) and
             File.dir?(Path.join(data, "recycler")) do
      raise "Install the Factorio 2.1.25 headless distribution with quality/recycler, or set FACTORIO_HEADLESS_BINARY to its real executable"
    end

    base = Path.join(project, "tmp")
    File.mkdir_p!(base)

    id = Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    artifacts = Path.join(base, "headless-" <> id)
    File.mkdir!(artifacts)
    # Factorio copies temporary scenario scripts with restrictive permissions.
    # Use OS-local scratch space, not a shared/FUSE project filesystem; retain
    # source snapshots in the project after the owned process has exited.
    directory = Path.join(System.tmp_dir!(), "effectorio-native-" <> id)
    File.mkdir!(directory)
    mods = Path.join(directory, "mods")
    File.mkdir!(mods)
    File.cp_r!(Path.join(project, "mods/effectorio"), Path.join(mods, "effectorio"))

    File.cp_r!(
      Path.join(project, "test/fixtures/headless/effectorio-native-tests"),
      Path.join(mods, "effectorio-native-tests")
    )

    mod_list =
      for {name, enabled} <- [
            {"base", true},
            {"recycler", true},
            {"quality", true},
            {"space-age", false},
            {"elevated-rails", false},
            {"effectorio", true},
            {"effectorio-native-tests", true}
          ],
          do: %{name: name, enabled: enabled}

    File.write!(Path.join(mods, "mod-list.json"), JSON.encode!(%{mods: mod_list}))
    config = Path.join(directory, "config.ini")

    if String.contains?(data <> directory, ["\n", "\r"]),
      do: raise("INI paths cannot contain newlines")

    File.write!(config, """
    [path]
    read-data=#{data}
    write-data=#{directory}
    [other]
    check-updates=false
    crash-log-upload-enabled=false
    """)

    args = [
      "--config",
      config,
      "--mod-directory",
      mods,
      "--test-scenario",
      @scenario,
      "--test-arg",
      @token,
      "--test-ticks",
      "600"
    ]

    manifest = %{
      binary: binary,
      directory: directory,
      artifacts: artifacts,
      args: args,
      scenario: @scenario,
      source_sha256: source_hashes(mods),
      mode: "offline-test-scenario",
      results: "script-output/native-results.json"
    }

    File.write!(Path.join(directory, "manifest.json"), JSON.encode!(manifest))
    File.write!(Path.join(artifacts, "manifest.json"), JSON.encode!(manifest))
    manifest
  end

  defp source_hashes(mods) do
    for path <- Path.wildcard(Path.join(mods, "**/*")), File.regular?(path), into: %{} do
      {Path.relative_to(path, mods),
       Base.encode16(:crypto.hash(:sha256, File.read!(path)), case: :lower)}
    end
  end

  def replay_source("InspectEquipment") do
    """
    match perform InspectEquipment(input.request) {
      Ok(s) -> {{accepted: True({}), slots: s.slots, error: ""}}
      Error(e) -> {{accepted: False({}), slots: [], error: e}}
    }
    """
  end

  def replay_source("InspectTransport") do
    """
    match perform InspectTransport(input.request) {
      Ok(s) -> {{accepted: True({}), name: s.name, direction: s.direction, lanes: s.lanes, error: ""}}
      Error(e) -> {{accepted: False({}), name: "", direction: 0, lanes: [], error: e}}
    }
    """
  end

  def replay_source("InspectProduction") do
    """
    match perform InspectProduction(input.request) {
      Ok(s) -> {{accepted: True({}), window: s.window, ticks: s.ticks, items: s.items, error: ""}}
      Error(e) -> {{accepted: False({}), window: "", ticks: 0, items: [], error: e}}
    }
    """
  end

  def replay_source("InspectMap") do
    """
    match perform InspectMap(input.request) {
      Ok(s) -> {{accepted: True({}), x: s.x, y: s.y, cell: s.cell, rows: s.rows, error: ""}}
      Error(e) -> {{accepted: False({}), x: 0, y: 0, cell: 0, rows: [], error: e}}
    }
    """
  end

  def replay_source(effect) when effect in ["SetBotRequests", "SetChestRequests"] do
    """
    match perform #{effect}(input.request) {
      Ok(s) -> {{accepted: True({}), requests: s.requests, error: ""}}
      Error(e) -> {{accepted: False({}), requests: [], error: e}}
    }
    """
  end

  def replay_source("InspectFluids") do
    """
    match perform InspectFluids(input.request) {
      Ok(s) -> {{accepted: True({}), entities: s.entities, error: ""}}
      Error(e) -> {{accepted: False({}), entities: [], error: e}}
    }
    """
  end

  def replay_source("InspectLogistics") do
    """
    match perform InspectLogistics(input.request) {
      Ok(s) -> {{accepted: True({}), covered: s.covered, roboports: s.roboports,
        construction_robots: s.construction_robots, logistic_robots: s.logistic_robots, error: ""}}
      Error(e) -> {{accepted: False({}), covered: False({}), roboports: 0,
        construction_robots: 0, logistic_robots: 0, error: e}}
    }
    """
  end

  def replay_source("PlaceGhost") do
    """
    match perform PlaceGhost(input.request) {
      Ok(s) -> {{accepted: True({}), name: s.name, x_milli: s.x_milli, marked: False({}), error: ""}}
      Error(e) -> {{accepted: False({}), name: "", x_milli: 0, marked: False({}), error: e}}
    }
    """
  end

  def replay_source("OrderDeconstruction") do
    """
    match perform OrderDeconstruction(input.request) {
      Ok(s) -> {{accepted: True({}), name: s.name, x_milli: s.x_milli, marked: s.marked, error: ""}}
      Error(e) -> {{accepted: False({}), name: "", x_milli: 0, marked: False({}), error: e}}
    }
    """
  end

  def replay_source("InspectEntity"), do: observation_source("InspectEntity", "entity")
  def replay_source("InspectMachine"), do: observation_source("InspectMachine", "machine")

  def replay_source(effect)
      when effect in ["Equip", "Transfer", "TransferQuality", "SetRecipe", "SetChestLimit"] do
    """
    match perform #{effect}(input.request) {
      Ok(r) -> {{accepted: True({}), count: r.count, error: ""}}
      Error(e) -> {{accepted: False({}), count: 0, error: e}}
    }
    """
  end

  defp observation_source(effect, field) do
    """
    match perform #{effect}(input.request) {
      Ok(s) -> {{accepted: True({}), name: s.#{field}.name, type: s.#{field}.type,
        x_milli: s.#{field}.x_milli, y_milli: s.#{field}.y_milli,
        inventory: s.#{field}.inventory, modules: s.#{field}.modules,
        input: s.#{field}.input, output: s.#{field}.output, fuel: s.#{field}.fuel, error: ""}}
      Error(e) -> {{accepted: False({}), name: "", type: "", x_milli: 0, y_milli: 0,
        inventory: [], modules: [], input: [], output: [], fuel: [], error: e}}
    }
    """
  end

  def collect(run) do
    File.cp_r!(run.directory, run.artifacts)
    run.artifacts
  end

  def read_json!(path), do: path |> read_bounded!() |> JSON.decode!()

  def read_jsonl!(path),
    do: path |> read_bounded!() |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

  defp read_bounded!(path) do
    if File.stat!(path).size > 1_048_576, do: raise("Oversized native test artifact: #{path}")
    File.read!(path)
  end
end
