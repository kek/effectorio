defmodule Effectorio.Web.FactoryTest do
  use ExUnit.Case, async: true
  alias Effectorio.Web.Factory

  @tag :tmp_dir
  test "remembers the last submitted launch form across restarts", %{tmp_dir: dir} do
    file = Path.join([dir, "state", "last-launch.json"])
    name = :"factory_#{System.unique_integer([:positive])}"
    opts = [name: name, launch_file: file]

    factory = start_supervised!({Factory, opts}, id: :first)
    assert %{"objective" => "", "rounds" => "0", "bot" => bot} = Factory.last_launch(name)
    assert is_binary(bot)

    form = %{"objective" => "Build a smelter column", "rounds" => "3", "bot" => "miner"}
    assert :ok = Factory.remember_launch(name, Map.put(form, "extra", "ignored"))
    assert Factory.last_launch(name) == form

    stop_supervised!(:first)
    refute Process.alive?(factory)

    start_supervised!({Factory, opts}, id: :second)
    assert Factory.last_launch(name) == form
  end

  @tag :tmp_dir
  test "falls back to defaults when the saved form is unreadable", %{tmp_dir: dir} do
    file = Path.join(dir, "last-launch.json")
    File.write!(file, "not json")
    name = :"factory_#{System.unique_integer([:positive])}"

    start_supervised!({Factory, name: name, launch_file: file})
    assert %{"objective" => "", "rounds" => "0"} = Factory.last_launch(name)
  end
end
