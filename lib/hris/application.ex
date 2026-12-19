defmodule Hris.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Pagar pengaman: produksi tanpa object storage S3 harus bersuara
    # di log boot, bukan diam-diam memakai disk lokal sementara.
    Hris.Attendance.Storage.warn_if_production_unsafe()

    children = [
      HrisWeb.Telemetry,
      Hris.Repo,
      {DNSCluster, query: Application.get_env(:hris, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Hris.PubSub},
      Hris.RateLimiter,
      {Oban, Application.fetch_env!(:hris, Oban)},
      # Start a worker by calling: Hris.Worker.start_link(arg)
      # {Hris.Worker, arg},
      # Start to serve requests, typically the last entry
      HrisWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Hris.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    HrisWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
