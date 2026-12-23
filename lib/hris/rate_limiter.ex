defmodule Hris.RateLimiter do
  @moduledoc """
  Rate limiting login/registrasi/magic-link (temuan audit keamanan
  19 Des 2026: login tanpa batas percobaan).

  Implementasi ringan tanpa dependensi baru: satu GenServer
  tersupervisi pemilik tabel ETS. Cukup untuk 1 machine Fly.io;
  bila kelak multi-machine, pindahkan hitungan ke penyimpanan
  bersama (mis. Hammer + backend bersama / Redis).

  Ambang (jendela geser, jeda progresif — BUKAN lockout permanen,
  supaya penyerang tidak bisa mengunci akun HR/System Admin):

    * Login gagal per email+IP: 5 kali / 5 menit, lalu jeda
      60 detik yang berlipat tiap kegagalan berikutnya
      (60 → 120 → 240 → maks 300 detik).
    * Login gagal per email (semua IP): 10 kali / 5 menit,
      jeda progresif yang sama.
    * Login gagal per IP (semua email, credential stuffing):
      20 kali / 5 menit, jeda progresif yang sama.
    * Registrasi per IP: 5 percobaan / jam.
    * Magic link gagal per IP: 10 kali / 5 menit, jeda progresif.
    * Lamaran publik (Sprint 14): per IP 5 submit/jam, per email
      3 submit/hari, per IP+lowongan 3 submit/jam, atomik. Submit
      gagal validasi dan honeypot tetap dihitung pemanggil.
    * Laporan K3 (Sprint 21 FR-19): per akun 10 laporan/jam,
      atomik; pesan jelas bila kena batas, tidak diblokir diam-diam.

  Percobaan yang sudah terblokir tidak dicatat, jadi blokir tidak
  bisa diperpanjang tanpa henti oleh penyerang. Login sukses
  mereset hitungan email (bukan hitungan IP).

  IP klien: header `fly-client-ip` (dipasang/ditimpa proxy Fly.io)
  bila valid, selain itu `remote_ip`. `x-forwarded-for` sengaja
  tidak dipercaya karena entri pertamanya bisa dipalsukan klien.

  Nonaktif di test lewat `config :hris, Hris.RateLimiter,
  enabled: false`; test rate limit mengaktifkannya sendiri.
  """

  use GenServer

  @table :hris_rate_limiter
  @login_window_seconds 300
  @login_email_ip_limit 5
  @login_email_limit 10
  @login_ip_limit 20
  @registration_window_seconds 3_600
  @registration_ip_limit 5
  @magic_window_seconds 300
  @magic_ip_limit 10
  @base_delay_seconds 60
  @max_delay_seconds 300
  # Entri disimpan lebih lama dari jendela hitung supaya jeda
  # progresif tetap terbaca; dibersihkan berkala.
  # 25 jam: jendela email lamaran per hari harus tetap terbaca.
  @retention_seconds 90_000
  @cleanup_interval_ms 600_000

  ## API publik

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Apakah percobaan login email+IP ini boleh jalan sekarang?"
  def check_login(ip, email, opts \\ []) do
    if enabled?() do
      GenServer.call(
        __MODULE__,
        {:check_login, normalize_ip(ip), normalize_email(email), now(opts)}
      )
    else
      :ok
    end
  end

  @doc "Catat satu kegagalan login email+IP."
  def record_login_failure(ip, email, opts \\ []) do
    if enabled?() do
      GenServer.call(
        __MODULE__,
        {:record_login_failure, normalize_ip(ip), normalize_email(email), now(opts)}
      )
    else
      :ok
    end
  end

  @doc "Login sukses: reset hitungan email (semua IP), bukan IP."
  def reset_login(email) do
    if enabled?() do
      GenServer.call(__MODULE__, {:reset_login, normalize_email(email)})
    else
      :ok
    end
  end

  @doc """
  Periksa sekaligus catat percobaan registrasi dari IP ini
  (atomik, supaya banjir paralel tidak lolos).
  """
  def check_and_record_registration(ip, opts \\ []) do
    if enabled?() do
      GenServer.call(__MODULE__, {:registration_attempt, normalize_ip(ip), now(opts)})
    else
      :ok
    end
  end

  @doc "Apakah percobaan magic link dari IP ini boleh jalan?"
  def check_magic_link(ip, opts \\ []) do
    if enabled?() do
      GenServer.call(__MODULE__, {:check_magic_link, normalize_ip(ip), now(opts)})
    else
      :ok
    end
  end

  @doc "Catat satu kegagalan magic link dari IP ini."
  def record_magic_link_failure(ip, opts \\ []) do
    if enabled?() do
      GenServer.call(__MODULE__, {:record_magic_link_failure, normalize_ip(ip), now(opts)})
    else
      :ok
    end
  end

  @doc """
  Periksa sekaligus catat submit lamaran publik (atomik): IP
  5/jam, email 3/hari, IP+lowongan 3/jam. Terblokir tidak dicatat.
  """
  def check_and_record_application(ip, email, job_opening_id, opts \\ []) do
    if enabled?() do
      GenServer.call(
        __MODULE__,
        {:application_attempt, normalize_ip(ip), normalize_email(email), job_opening_id,
         now(opts)}
      )
    else
      :ok
    end
  end

  @doc """
  Periksa sekaligus catat laporan K3 dari akun ini (Sprint 21):
  maks 10 laporan/jam/akun, atomik. Terblokir tidak dicatat.
  """
  def check_and_record_k3_report(user_id, opts \\ []) do
    if enabled?() do
      GenServer.call(__MODULE__, {:k3_report_attempt, user_id, now(opts)})
    else
      :ok
    end
  end

  @doc "Hapus semua hitungan (untuk test)."
  def reset_all do
    GenServer.call(__MODULE__, :reset_all)
  end

  @doc """
  IP klien dari header + remote_ip. `fly-client-ip` yang valid
  menang; selain itu remote_ip; tidak dikenal → "unknown".
  """
  def client_ip(headers, remote_ip) do
    fly_ip =
      Enum.find_value(headers, fn
        {"fly-client-ip", value} -> value
        _ -> nil
      end)

    cond do
      valid_ip?(fly_ip) -> normalize_ip(fly_ip)
      true -> normalize_ip(remote_ip)
    end
  end

  defp enabled? do
    Application.get_env(:hris, __MODULE__, []) |> Keyword.get(:enabled, true)
  end

  defp now(opts), do: Keyword.get(opts, :now, System.system_time(:second))

  defp normalize_email(email) when is_binary(email),
    do: email |> String.trim() |> String.downcase()

  defp normalize_email(_), do: ""

  defp normalize_ip(ip) when is_tuple(ip) do
    case :inet.ntoa(ip) do
      {:error, _} -> "unknown"
      chars -> List.to_string(chars)
    end
  end

  defp normalize_ip(ip) when is_binary(ip) do
    ip = String.trim(ip)
    if valid_ip?(ip), do: ip, else: "unknown"
  end

  defp normalize_ip(_), do: "unknown"

  defp valid_ip?(ip) when is_binary(ip) do
    match?({:ok, _}, :inet.parse_address(String.to_charlist(String.trim(ip))))
  end

  defp valid_ip?(_), do: false

  ## GenServer

  @impl true
  def init(_opts) do
    table = :ets.new(@table, [:named_table, :set, :protected])
    schedule_cleanup()
    {:ok, %{table: table}}
  end

  @impl true
  def handle_call({:check_login, ip, email, now}, _from, state) do
    reply =
      [
        {{:login_email_ip, email, ip}, @login_email_ip_limit},
        {{:login_email, email}, @login_email_limit},
        {{:login_ip, ip}, @login_ip_limit}
      ]
      |> Enum.map(fn {key, limit} ->
        blocked_retry_after(key, limit, @login_window_seconds, now)
      end)
      |> Enum.max()

    {:reply, reply_to_result(reply), state}
  end

  def handle_call({:record_login_failure, ip, email, now}, _from, state) do
    record({:login_email_ip, email, ip}, now)
    record({:login_email, email}, now)
    record({:login_ip, ip}, now)
    {:reply, :ok, state}
  end

  def handle_call({:reset_login, email}, _from, state) do
    :ets.delete(@table, {:login_email, email})

    :ets.select_delete(@table, [
      {{{:login_email_ip, email, :_}, :_}, [], [true]}
    ])

    {:reply, :ok, state}
  end

  def handle_call({:registration_attempt, ip, now}, _from, state) do
    key = {:registration_ip, ip}
    entries = entries_in_window(key, @registration_window_seconds, now)

    if length(entries) >= @registration_ip_limit do
      retry_after = List.last(entries) + @registration_window_seconds - now
      {:reply, {:error, max(retry_after, 1)}, state}
    else
      record(key, now)
      {:reply, :ok, state}
    end
  end

  def handle_call({:application_attempt, ip, email, job_opening_id, now}, _from, state) do
    checks = [
      {{:application_ip, ip}, 5, 3_600},
      {{:application_email, email}, 3, 86_400},
      {{:application_ip_opening, ip, job_opening_id}, 3, 3_600}
    ]

    blocked =
      Enum.find_value(checks, fn {key, limit, window} ->
        entries = entries_in_window(key, window, now)

        if length(entries) >= limit do
          max(List.last(entries) + window - now, 1)
        end
      end)

    if blocked do
      {:reply, {:error, blocked}, state}
    else
      Enum.each(checks, fn {key, _limit, _window} -> record(key, now) end)
      {:reply, :ok, state}
    end
  end

  def handle_call({:check_magic_link, ip, now}, _from, state) do
    retry = blocked_retry_after({:magic_ip, ip}, @magic_ip_limit, @magic_window_seconds, now)
    {:reply, reply_to_result(retry), state}
  end

  def handle_call({:record_magic_link_failure, ip, now}, _from, state) do
    record({:magic_ip, ip}, now)
    {:reply, :ok, state}
  end

  def handle_call({:k3_report_attempt, user_id, now}, _from, state) do
    key = {:k3_report_user, user_id}
    entries = entries_in_window(key, 3_600, now)

    if length(entries) >= 10 do
      retry_after = List.last(entries) + 3_600 - now
      {:reply, {:error, max(retry_after, 1)}, state}
    else
      record(key, now)
      {:reply, :ok, state}
    end
  end

  def handle_call(:reset_all, _from, state) do
    :ets.delete_all_objects(@table)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:cleanup, state) do
    cutoff = System.system_time(:second) - @retention_seconds

    :ets.foldl(
      fn {key, timestamps}, _acc ->
        case Enum.filter(timestamps, &(&1 > cutoff)) do
          [] -> :ets.delete(@table, key)
          kept -> :ets.insert(@table, {key, kept})
        end

        :ok
      end,
      :ok,
      @table
    )

    schedule_cleanup()
    {:noreply, state}
  end

  defp schedule_cleanup, do: Process.send_after(self(), :cleanup, @cleanup_interval_ms)

  defp reply_to_result(0), do: :ok
  defp reply_to_result(retry_after), do: {:error, retry_after}

  # Detik sampai boleh coba lagi, 0 bila tidak terblokir. Jeda
  # progresif dihitung dari kegagalan terakhir dalam jendela.
  defp blocked_retry_after(key, limit, window, now) do
    entries = entries_in_window(key, window, now)
    count = length(entries)

    if count >= limit do
      delay = min(@base_delay_seconds * Integer.pow(2, count - limit), @max_delay_seconds)
      max(hd(entries) + delay - now, 0)
    else
      0
    end
  end

  # Timestamp terbaru dulu, hanya yang di dalam jendela.
  defp entries_in_window(key, window, now) do
    case :ets.lookup(@table, key) do
      [{^key, timestamps}] -> Enum.filter(timestamps, &(&1 > now - window))
      [] -> []
    end
  end

  defp record(key, now) do
    timestamps =
      case :ets.lookup(@table, key) do
        [{^key, existing}] -> [now | Enum.filter(existing, &(&1 > now - @retention_seconds))]
        [] -> [now]
      end

    :ets.insert(@table, {key, timestamps})
  end
end
