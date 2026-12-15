defmodule Hris.Release do
  @moduledoc """
  Tugas release untuk deploy (Sprint 8): migrasi database dari dalam
  Elixir release, tanpa Mix di server.

  Dipakai Fly.io lewat `release_command = "/app/bin/migrate"` di
  `fly.toml`, yang menjalankan `bin/hris eval "Hris.Release.migrate"`.
  """

  @app :hris

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
