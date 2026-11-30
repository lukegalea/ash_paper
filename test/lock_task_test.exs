defmodule Mix.Tasks.Paper.LockTest do
  # async: false: the task reads its modules from the :ash_paper application env, and writes
  # priv/paper.lock.json under the working directory.
  use ExUnit.Case, async: false

  alias AshPaper.Schema
  alias AshPaper.Test.{Manual, ManualSchema, ManualSchemaBumped, ManualSchemaReshaped}
  alias Mix.Tasks.Paper.Lock

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    previous = for key <- [:schemas, :layouts], do: {key, Application.fetch_env(:ash_paper, key)}
    File.mkdir_p!(Path.join(tmp_dir, "priv"))

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, value} -> Application.put_env(:ash_paper, key, value)
          :error -> Application.delete_env(:ash_paper, key)
        end
      end
    end)
  end

  defp lock(tmp_dir, schema, args \\ []) do
    Application.put_env(:ash_paper, :schemas, [schema])
    Application.put_env(:ash_paper, :layouts, [Manual])
    File.cd!(tmp_dir, fn -> Lock.run(args) end)
    tmp_dir |> Path.join("priv/paper.lock.json") |> File.read!() |> Jason.decode!()
  end

  test "locks a schema with sections, and refuses a changed section shape under the same version",
       %{tmp_dir: tmp_dir} do
    locked = lock(tmp_dir, ManualSchema)

    assert locked["schema:manual"] == %{
             "version" => 1,
             "hash" => Schema.hash(ManualSchema),
             "history" => %{}
           }

    assert lock(tmp_dir, ManualSchema, ["--check"]) == locked
    assert Schema.hash(ManualSchemaReshaped) != Schema.hash(ManualSchema)

    assert_raise Mix.Error,
                 ~r/schema:manual changed but its version is still 1; bump the version/,
                 fn ->
                   lock(tmp_dir, ManualSchemaReshaped)
                 end

    assert lock(tmp_dir, ManualSchemaBumped)["schema:manual"] == %{
             "version" => 2,
             "hash" => Schema.hash(ManualSchemaBumped),
             "history" => %{"1" => Schema.hash(ManualSchema)}
           }
  end
end
