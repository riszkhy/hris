defmodule Hris.Notifications do
  @moduledoc """
  Notifikasi in-app + email (FR-10, Sprint 12, disetujui Riszkhy
  21 Des 2026; OI-15 channel in-app + email, WhatsApp di luar scope;
  peristiwa registrasi tidak dinotifikasi).

  Prinsip penerima (spesifikasi §3): hanya akun `aktif`; pelaku dan
  pemohon tidak menerima kabar antrean atas pengajuannya sendiri;
  penerima berbasis permission = semua pemegangnya termasuk role
  custom + System Admin; atasan = snapshot pengajuan; atasan tanpa
  akun aktif dialihkan ke pemegang permission tahap HR; karyawan
  tanpa akun dilewati dan terhitung (`skipped_without_account`).

  Konsistensi (§8.4): perubahan bisnis + baris notifikasi + delivery
  + enqueue job email satu transaksi lewat `transact/1`; broadcast
  PubSub sesudah commit. Kegagalan tulis notifikasi menggagalkan
  transaksi yang sama (tidak ada keputusan tanpa kabar yang hilang
  diam-diam); penerima kosong adalah keadaan sah, bukan error.

  Email tidak pernah diklaim terkirim selama mailer belum aktif:
  adapter Swoosh Logger berarti belum terkonfigurasi dan delivery
  ditandai `tertunda_prasyarat` (lihat `mailer_configured?/0`).
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User
  alias Hris.Employees.Employee
  alias Hris.Notifications.{Delivery, Notification, Preference}
  alias Hris.Notifications.Workers.EmailDelivery
  alias Hris.Repo

  @queue_key :hris_notifications_broadcast_queue

  def event_types, do: Notification.event_types()
  def categories, do: Notification.categories()

  @doc "Topik PubSub badge real-time per user."
  def topic(user_id), do: "notifications:user:#{user_id}"

  @doc """
  True bila mailer benar-benar bisa mengirim: adapter aktif bukan
  Swoosh Logger (fallback produksi sebelum secret Mailgun dipasang)
  dan bukan kosong. Dev (Local) dan test (Test) terhitung
  terkonfigurasi untuk keperluan masing-masing.
  """
  def mailer_configured? do
    adapter =
      :hris
      |> Application.get_env(Hris.Mailer, [])
      |> Keyword.get(:adapter)

    adapter not in [nil, Swoosh.Adapters.Logger]
  end

  @doc """
  Jalankan `fun` dalam satu transaksi database; notifikasi yang
  dibuat di dalamnya di-broadcast via PubSub sesudah commit.
  `fun` mengembalikan `{:ok, _}` / `{:error, _}` seperti fungsi
  konteks yang ada; `{:error, _}` me-rollback transaksi dan
  dikembalikan apa adanya.
  """
  def transact(fun) when is_function(fun, 0) do
    previous = Process.get(@queue_key)
    Process.put(@queue_key, [])

    try do
      result =
        Repo.transaction(fn ->
          case fun.() do
            {:ok, _} = ok -> ok
            {:error, reason} -> Repo.rollback(reason)
            other -> other
          end
        end)

      queued = Process.get(@queue_key, [])

      case result do
        {:ok, {:ok, _} = ok} ->
          broadcast_created(queued)
          ok

        {:ok, other} ->
          broadcast_created(queued)
          other

        {:error, reason} ->
          {:error, reason}
      end
    after
      if previous, do: Process.put(@queue_key, previous), else: Process.delete(@queue_key)
    end
  end

  @doc """
  Buat notifikasi untuk daftar penerima + jadwalkan email.
  Idempoten: `dedupe_key` yang sudah ada untuk penerima dilewati
  (`on_conflict: :nothing` pada indeks unik), bukan error. Penerima
  yang tidak aktif/tidak ada dilewati terhitung. Dipanggil di dalam
  `transact/1` bersama perubahan bisnisnya; di luar itu, fungsi ini
  membuka transaksinya sendiri dan broadcast sesudah commit.

  Mengembalikan `{:ok, %{created: n, skipped_duplicate: n,
  skipped_inactive: n}}`.
  """
  def notify(recipient_user_ids, attrs) when is_list(recipient_user_ids) and is_map(attrs) do
    if Process.get(@queue_key) do
      {:ok, do_notify(recipient_user_ids, attrs)}
    else
      transact(fn -> {:ok, do_notify(recipient_user_ids, attrs)} end)
    end
  end

  defp do_notify(recipient_user_ids, attrs) do
    ids = recipient_user_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    active_ids =
      if ids == [] do
        MapSet.new()
      else
        MapSet.new(
          Repo.all(from u in User, where: u.id in ^ids and u.status == "aktif", select: u.id)
        )
      end

    Enum.reduce(ids, %{created: 0, skipped_duplicate: 0, skipped_inactive: 0}, fn user_id, acc ->
      if MapSet.member?(active_ids, user_id) do
        case insert_notification(user_id, attrs) do
          :created -> %{acc | created: acc.created + 1}
          :duplicate -> %{acc | skipped_duplicate: acc.skipped_duplicate + 1}
        end
      else
        %{acc | skipped_inactive: acc.skipped_inactive + 1}
      end
    end)
  end

  defp insert_notification(user_id, attrs) do
    changeset =
      Notification.changeset(%Notification{}, Map.put(attrs, :recipient_user_id, user_id))

    case Repo.insert(changeset,
           on_conflict: :nothing,
           conflict_target: [:recipient_user_id, :dedupe_key]
         ) do
      {:ok, %Notification{id: nil}} ->
        :duplicate

      {:ok, %Notification{} = notification} ->
        insert_delivery(notification)
        queue_broadcast(user_id)
        :created

      {:error, changeset} ->
        # Kegagalan tulis notifikasi menggagalkan transaksi bisnis
        # yang sama (§8.4), bukan hilang diam-diam.
        raise Ecto.InvalidChangesetError, action: :insert, changeset: changeset
    end
  end

  defp insert_delivery(%Notification{} = notification) do
    if email_enabled?(notification.recipient_user_id, notification.category) do
      {:ok, delivery} =
        %Delivery{}
        |> Delivery.changeset(%{
          notification_id: notification.id,
          recipient_user_id: notification.recipient_user_id,
          channel: "email",
          status: "menunggu"
        })
        |> Repo.insert()

      {:ok, _job} = delivery.id |> EmailDelivery.new_job() |> Oban.insert()
      delivery
    else
      {:ok, delivery} =
        %Delivery{}
        |> Delivery.changeset(%{
          notification_id: notification.id,
          recipient_user_id: notification.recipient_user_id,
          channel: "email",
          status: "dilewati_preferensi"
        })
        |> Repo.insert()

      delivery
    end
  end

  defp queue_broadcast(user_id) do
    case Process.get(@queue_key) do
      nil -> broadcast_created([user_id])
      queued -> Process.put(@queue_key, [user_id | queued])
    end
  end

  defp broadcast_created(user_ids) do
    user_ids
    |> Enum.uniq()
    |> Enum.each(fn user_id ->
      Phoenix.PubSub.broadcast(Hris.PubSub, topic(user_id), {:notification_created, user_id})
    end)
  end

  defp broadcast_read(user_id) do
    Phoenix.PubSub.broadcast(Hris.PubSub, topic(user_id), {:notifications_read, user_id})
  end

  ## Penerima berbasis karyawan

  @doc """
  User id aktif terhubung ke karyawan `employee_id`, atau nil bila
  karyawan tidak ada / belum terhubung akun / akunnya tidak aktif.
  """
  def active_user_id_for_employee(nil), do: nil

  def active_user_id_for_employee(employee_id) do
    Repo.one(
      from e in Employee,
        join: u in User,
        on: u.id == e.user_id,
        where: e.id == ^employee_id and u.status == "aktif",
        select: u.id
    )
  end

  @doc """
  Kabari karyawan `employee_id` (pemohon/pemilik slip/dll).
  Tanpa akun aktif: dilewati dan terhitung
  `skipped_without_account: 1`. `opts[:exclude_user_ids]` dilewati
  tanpa hitungan (pelaku peristiwa).
  """
  def notify_employee(employee_id, attrs, opts \\ []) do
    exclude = Keyword.get(opts, :exclude_user_ids, [])

    case active_user_id_for_employee(employee_id) do
      nil ->
        {:ok,
         %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 1}}

      user_id ->
        if user_id in exclude do
          {:ok,
           %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}}
        else
          {:ok, result} = notify([user_id], attrs)
          {:ok, Map.put(result, :skipped_without_account, 0)}
        end
    end
  end

  @doc "Gabungkan beberapa hasil `notify/2`/`notify_employee/3` jadi satu hitungan."
  def merge_results(results) do
    Enum.reduce(
      results,
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0},
      fn result, acc ->
        Map.merge(acc, result, fn _key, a, b -> a + b end)
      end
    )
  end

  ## Daftar & baca (halaman /notifikasi)

  def unread_count(user_id) do
    Repo.aggregate(
      from(n in Notification, where: n.recipient_user_id == ^user_id and is_nil(n.read_at)),
      :count
    )
  end

  @doc """
  Notifikasi milik user, terbaru dulu. Opsi: `:unread` (boolean),
  `:limit` (default 20), `:offset` (default 0).
  """
  def list_for_user(user_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)
    offset = Keyword.get(opts, :offset, 0)

    Notification
    |> where([n], n.recipient_user_id == ^user_id)
    |> filter_unread(Keyword.get(opts, :unread, false))
    |> order_by([n], desc: n.inserted_at, desc: n.id)
    |> limit(^limit)
    |> offset(^offset)
    |> Repo.all()
  end

  defp filter_unread(query, true), do: where(query, [n], is_nil(n.read_at))
  defp filter_unread(query, _false), do: query

  @doc "Tandai satu notifikasi milik sendiri dibaca. Id milik orang lain tidak mengubah apa pun."
  def mark_read(user_id, notification_id) do
    now = DateTime.utc_now(:second)

    {count, _} =
      Repo.update_all(
        from(n in Notification,
          where:
            n.id == ^notification_id and n.recipient_user_id == ^user_id and is_nil(n.read_at)
        ),
        set: [read_at: now, updated_at: now]
      )

    if count > 0, do: broadcast_read(user_id)
    {:ok, count}
  end

  def mark_all_read(user_id) do
    now = DateTime.utc_now(:second)

    {count, _} =
      Repo.update_all(
        from(n in Notification, where: n.recipient_user_id == ^user_id and is_nil(n.read_at)),
        set: [read_at: now, updated_at: now]
      )

    if count > 0, do: broadcast_read(user_id)
    {:ok, count}
  end

  ## Preferensi email per kategori

  @doc "True bila email kategori ini menyala untuk user (tidak ada baris = aktif)."
  def email_enabled?(user_id, category) do
    case Repo.one(
           from p in Preference,
             where: p.user_id == ^user_id and p.category == ^category and p.channel == "email",
             select: p.enabled
         ) do
      nil -> true
      enabled -> enabled
    end
  end

  @doc "Peta kategori -> email aktif untuk user (semua kategori, default aktif)."
  def email_preferences(user_id) do
    stored =
      Repo.all(
        from p in Preference,
          where: p.user_id == ^user_id and p.channel == "email",
          select: {p.category, p.enabled}
      )
      |> Map.new()

    Map.new(categories(), fn category -> {category, Map.get(stored, category, true)} end)
  end

  # Kategori valid mengikuti Notification.categories() (daftar
  # tumbuh per sprint; guard lama tertinggal kategori baru).
  def set_email_preference(user_id, category, enabled) when is_boolean(enabled) do
    if category not in categories() do
      {:error, :unknown_category}
    else
      do_set_email_preference(user_id, category, enabled)
    end
  end

  defp do_set_email_preference(user_id, category, enabled) do
    %Preference{}
    |> Preference.changeset(%{
      user_id: user_id,
      category: category,
      channel: "email",
      enabled: enabled
    })
    |> Repo.insert(
      on_conflict: [set: [enabled: enabled, updated_at: DateTime.utc_now(:second)]],
      conflict_target: [:user_id, :category, :channel]
    )
  end

  ## Audit email (Setting -> Audit, System Admin)

  @doc """
  Ringkasan pengiriman email notifikasi untuk Setting → Audit:
  hitungan `tertunda_prasyarat`/`gagal` 30 hari terakhir + daftar
  `limit` terakhir (penerima + judul ter-preload).
  """
  def email_delivery_audit(limit \\ 20) do
    since = DateTime.add(DateTime.utc_now(:second), -30 * 86_400, :second)

    counts =
      Repo.all(
        from d in Delivery,
          where: d.status in ["tertunda_prasyarat", "gagal"] and d.inserted_at >= ^since,
          group_by: d.status,
          select: {d.status, count(d.id)}
      )
      |> Map.new()

    recent =
      Repo.all(
        from d in Delivery,
          order_by: [desc: d.inserted_at, desc: d.id],
          limit: ^limit,
          preload: [:recipient_user, :notification]
      )

    %{
      tertunda_prasyarat_30d: Map.get(counts, "tertunda_prasyarat", 0),
      gagal_30d: Map.get(counts, "gagal", 0),
      recent: recent
    }
  end
end
