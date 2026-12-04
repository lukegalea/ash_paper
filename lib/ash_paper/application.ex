defmodule AshPaper.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [{Task.Supervisor, name: AshPaper.RenderSupervisor}]
    Supervisor.start_link(children, strategy: :one_for_one, name: AshPaper.Supervisor)
  end
end
