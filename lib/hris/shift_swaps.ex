defmodule Hris.ShiftSwaps do
  @moduledoc """
  Tukar shift antar karyawan (FR-18, Sprint 20, disetujui Riszkhy
  23 Des 2026 termasuk semua default usulan OI-52..OI-58).

  Bentuk: tukar shift tanggal sama + tukar hari tanggal beda
  (pihak pengganti tidak punya penugasan pada tanggal yang
  digantikan, §2.2 spesifikasi). Cara: tunjuk rekan + papan
  tawaran terbuka maks 3 per karyawan, klaim pertama yang sah
  mengunci tawaran atomik (kunci baris + slot unik database).
  Alur rekan -> atasan penilai snapshot (dua atasan bila beda,
  tanpa atasan/konflik persetujuan diri ke antrean HR), tidak ada
  persetujuan diri.

  Batas default terkonfigurasi (`config :hris, :shift_swaps`):
  ajukan paling lambat 24 jam sebelum shift paling awal, maks
  60 hari ke depan, belum tuntas 12 jam sebelum shift
  kedaluwarsa, jeda istirahat < 8 jam tolak keras dan 8-<11 jam
  peringatan konfirmasi atasan tercatat. Departemen sama wajib,
  jabatan beda peringatan.

  Pemeriksaan bentrok (absensi/cuti/lembur/kontrak/offboarding/
  tukar aktif/pelatihan/jeda) dijalankan ulang di setiap transisi
  dalam transaksi transisi itu; jadwal yang berubah dari snapshot
  membuat pengajuan kedaluwarsa berpenanda. Persetujuan terakhir
  memecah penugasan periode kedua pihak dalam transaksi yang sama
  (segmen satu hari berpenanda `swap_request_id`), sehingga
  absensi/Shift Saya/payroll membaca jadwal hasil tukar yang
  sama. Pembatalan HR sesudah disetujui menjalankan transaksi
  kebalikan sebelum shift mulai.

  Notifikasi kategori `tukar_shift` dalam transaksi yang sama,
  email tanpa alasan tukar. Alasan hanya pihak/atasan penilai/
  pemegang `shift_swaps.view`; papan tawaran tanpa alasan.
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Authorization
  alias Hris.Employees.Employee
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Notifications
  alias Hris.Offboarding.EmployeeOffboarding
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Repo
  alias Hris.Scheduling.{Shift, ShiftAssignment}
  alias Hris.ShiftSwaps.{History, Request, Slot}
  alias Hris.Training.{Participant, Session}

  @preloads [
    :requester_shift,
    :counterpart_shift,
    :approver1_employee,
    :approver2_employee,
    requester: [:department, :position],
    counterpart: [:department, :position]
  ]

  ## Konfigurasi default usulan (OI-53/OI-56)

  defp cfg(key, default) do
    :hris
    |> Application.get_env(:shift_swaps, [])
    |> Keyword.get(key, default)
  end

  def submit_lead_hours, do: cfg(:submit_lead_hours, 24)
  def max_ahead_days, do: cfg(:max_ahead_days, 60)
  def expire_lead_hours, do: cfg(:expire_lead_hours, 12)
  def rest_hard_hours, do: cfg(:rest_hard_hours, 8)
  def rest_warn_hours, do: cfg(:rest_warn_hours, 11)
  def max_open_offers, do: cfg(:max_open_offers, 3)

  ## Permission & identitas

  def can_view_permission?(user),
    do: Authorization.can?(user, "shift_swaps.view") or can_manage?(user)

  def can_manage?(user), do: Authorization.can?(user, "shift_swaps.manage")

  @doc "Data karyawan terhubung akun login, atau nil."
  def employee_for_user(%User{id: user_id}) do
    Employee
    |> where([e], e.user_id == ^user_id)
    |> preload([:department, :position, :supervisor])
    |> Repo.one()
  end

  def employee_for_user(_user), do: nil

  @doc "Flag menu sidebar: karyawan terhubung / punya bawahan langsung."
  def menu_flags(%User{} = user) do
    case employee_for_user(user) do
      nil ->
        %{employee: false, atasan: false}

      employee ->
        %{
          employee: true,
          atasan:
            Repo.exists?(
              from e in Employee, where: e.supervisor_id == ^employee.id and e.active == true
            )
        }
    end
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc "Pilihan rekan tunjuk: departemen sama, aktif, punya akun aktif."
  def counterpart_options(%Employee{} = employee) do
    if employee.department_id do
      Repo.all(
        from e in Employee,
          join: u in User,
          on: u.id == e.user_id,
          where:
            e.department_id == ^employee.department_id and e.id != ^employee.id and
              e.active == true and u.status == "aktif",
          order_by: [asc: e.name],
          select: {fragment("? || ' (' || ? || ')'", e.name, e.employee_code), e.id}
      )
    else
      []
    end
  end

  def counterpart_options(_employee), do: []

  ## Otorisasi lihat (§11): satu fungsi untuk UI/query/export

  @doc """
  True bila user boleh melihat pengajuan: pengaju/rekan, atasan
  penilai snapshot, atasan langsung kedua pihak, atau pemegang
  `shift_swaps.view`/`manage`.
  """
  def can_view?(%User{} = user, %Request{} = request) do
    cond do
      can_view_permission?(user) ->
        true

      true ->
        case employee_for_user(user) do
          nil ->
            false

          employee ->
            employee.id in [request.requester_id, request.counterpart_id] or
              employee.id in [
                request.approver1_employee_id,
                request.approver2_employee_id
              ] or
              direct_supervisor_of_party?(employee.id, request)
        end
    end
  end

  def can_view?(_user, _request), do: false

  defp direct_supervisor_of_party?(employee_id, request) do
    party_ids = Enum.reject([request.requester_id, request.counterpart_id], &is_nil/1)

    Repo.exists?(
      from e in Employee, where: e.id in ^party_ids and e.supervisor_id == ^employee_id
    )
  end

  @doc "Detail pengajuan untuk user berhak; URL langsung tanpa hak ditolak."
  def get_for_user(%User{} = user, id) do
    with {:ok, id} <- parse_id(id),
         %Request{} = request <- Repo.get(Request, id),
         true <- can_view?(user, request) do
      {:ok, preload_request(request)}
    else
      false -> {:error, :unauthorized}
      _ -> {:error, :not_found}
    end
  end

  def get_for_user(_user, _id), do: {:error, :unauthorized}

  def preload_request(%Request{} = request) do
    request
    |> Repo.preload(@preloads)
    |> Map.put(:history_entries, list_history(request.id))
  end

  def list_history(request_id) do
    Repo.all(
      from h in History,
        where: h.request_id == ^request_id,
        order_by: [asc: h.inserted_at, asc: h.id],
        preload: [:actor_employee, :actor_user]
    )
  end

  ## Daftar

  @doc "Pengajuan saya sebagai pengaju (termasuk tawaran), terbaru dulu."
  def list_mine(employee_id) do
    Request
    |> where([r], r.requester_id == ^employee_id)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> preload(^@preloads)
    |> Repo.all()
  end

  @doc "Permintaan masuk sebagai rekan ditunjuk/diklaim, terbaru dulu."
  def list_incoming(employee_id) do
    Request
    |> where([r], r.counterpart_id == ^employee_id)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> preload(^@preloads)
    |> Repo.all()
  end

  @doc """
  Papan tawaran layak klaim karyawan ini: departemen sama, bukan
  tawaran sendiri, belum kedaluwarsa. Alasan tidak pernah ikut.
  """
  def list_board(employee, opts \\ [])

  def list_board(%Employee{} = employee, opts) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    if employee.department_id do
      Request
      |> join(:inner, [r], e in assoc(r, :requester))
      |> where(
        [r, e],
        r.status == "tawaran_terbuka" and r.requester_id != ^employee.id and
          e.department_id == ^employee.department_id and r.expires_at > ^now
      )
      |> order_by([r], asc: r.requester_date, asc: r.inserted_at)
      |> preload(^@preloads)
      |> Repo.all()
      |> Enum.map(&%{&1 | reason: nil})
    else
      []
    end
  end

  def list_board(_employee, _opts), do: []

  @doc """
  Antrean penilaian user (slot atasan dirinya / slot HR bila
  `shift_swaps.manage`) + yang pernah ia nilai/pantau.
  """
  def list_approver(%User{} = user) do
    employee = employee_for_user(user)
    employee_id = employee && employee.id
    hr? = can_manage?(user)

    queue =
      Request
      |> where([r], r.status == "menunggu_atasan")
      |> approver_scope(employee_id, hr?, true)
      |> order_by([r], asc: r.inserted_at)
      |> preload(^@preloads)
      |> Repo.all()
      |> Enum.reject(&party?(employee_id, &1))

    monitored =
      Request
      |> approver_scope(employee_id, hr?, false)
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(50)
      |> preload(^@preloads)
      |> Repo.all()
      |> Enum.reject(&party?(employee_id, &1))

    %{queue: queue, monitored: monitored, employee: employee}
  end

  defp approver_scope(query, employee_id, hr?, undecided_only?) do
    cond do
      employee_id && hr? && undecided_only? ->
        where(
          query,
          [r],
          (r.approver1_employee_id == ^employee_id and is_nil(r.approver1_decision)) or
            (r.approver2_employee_id == ^employee_id and is_nil(r.approver2_decision)) or
            (r.approver1_is_hr == true and is_nil(r.approver1_decision)) or
            (r.approver2_is_hr == true and is_nil(r.approver2_decision))
        )

      employee_id && hr? ->
        where(
          query,
          [r],
          r.approver1_employee_id == ^employee_id or
            r.approver2_employee_id == ^employee_id or
            r.approver1_is_hr == true or r.approver2_is_hr == true
        )

      employee_id && undecided_only? ->
        where(
          query,
          [r],
          (r.approver1_employee_id == ^employee_id and is_nil(r.approver1_decision)) or
            (r.approver2_employee_id == ^employee_id and is_nil(r.approver2_decision))
        )

      employee_id ->
        where(
          query,
          [r],
          r.approver1_employee_id == ^employee_id or r.approver2_employee_id == ^employee_id
        )

      hr? && undecided_only? ->
        where(
          query,
          [r],
          (r.approver1_is_hr == true and is_nil(r.approver1_decision)) or
            (r.approver2_is_hr == true and is_nil(r.approver2_decision))
        )

      hr? ->
        where(query, [r], r.approver1_is_hr == true or r.approver2_is_hr == true)

      true ->
        where(query, [r], false)
    end
  end

  defp party?(nil, _request), do: false

  defp party?(employee_id, request),
    do: employee_id in [request.requester_id, request.counterpart_id]

  @doc "Semua pengajuan untuk HR berizin + filter status/departemen/tanggal/cari."
  def list_hr(filters \\ %{}) do
    Request
    |> join(:inner, [r], req in assoc(r, :requester))
    |> join(:left, [r], cp in assoc(r, :counterpart))
    |> filter_status(filters[:status] || filters["status"])
    |> filter_department(filters[:department_id] || filters["department_id"])
    |> filter_dates(
      filters[:date_from] || filters["date_from"],
      filters[:date_to] || filters["date_to"]
    )
    |> filter_search(filters[:search] || filters["search"])
    |> order_by([r], desc: r.requester_date, desc: r.id)
    |> preload(^@preloads)
    |> Repo.all()
  end

  defp filter_status(query, status)
       when status in ~w(tawaran_terbuka menunggu_rekan menunggu_atasan disetujui selesai ditolak_rekan ditolak_atasan dibatalkan kedaluwarsa) do
    where(query, [r], r.status == ^status)
  end

  defp filter_status(query, _status), do: query

  defp filter_department(query, department_id) do
    case parse_id(department_id) do
      {:ok, id} ->
        where(query, [_r, req, cp], req.department_id == ^id or cp.department_id == ^id)

      _ ->
        query
    end
  end

  defp filter_dates(query, date_from, date_to) do
    query =
      case parse_date(date_from) do
        {:ok, date} -> where(query, [r], r.requester_date >= ^date)
        _ -> query
      end

    case parse_date(date_to) do
      {:ok, date} -> where(query, [r], r.requester_date <= ^date)
      _ -> query
    end
  end

  defp filter_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" ->
        query

      term ->
        pattern = "%" <> String.replace(term, ["%", "_"], "") <> "%"
        where(query, [_r, req, cp], ilike(req.name, ^pattern) or ilike(cp.name, ^pattern))
    end
  end

  defp filter_search(query, _search), do: query

  @doc "Strip ringkasan layar karyawan."
  def summary_for_employee(%Employee{} = employee, opts \\ []) do
    today = Keyword.get(opts, :today, Attendance.jakarta_today())

    %{
      waiting_me:
        Repo.aggregate(
          from(r in Request,
            where: r.counterpart_id == ^employee.id and r.status == "menunggu_rekan"
          ),
          :count
        ),
      my_offers:
        Repo.aggregate(
          from(r in Request,
            where: r.requester_id == ^employee.id and r.status == "tawaran_terbuka"
          ),
          :count
        ),
      approved_upcoming:
        Repo.aggregate(
          from(r in Request,
            where:
              r.status == "disetujui" and
                (r.requester_id == ^employee.id or r.counterpart_id == ^employee.id) and
                (r.requester_date >= ^today or r.counterpart_date >= ^today)
          ),
          :count
        )
    }
  end

  @doc "Panel dashboard HR (gate shift_swaps.view di pemanggil)."
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    stale_cutoff = DateTime.add(Attendance.utc_now(), -2 * 86_400, :second)
    until = Date.add(today, 7)

    approved_soon =
      Request
      |> where(
        [r],
        r.status == "disetujui" and
          ((r.requester_date >= ^today and r.requester_date <= ^until) or
             (r.counterpart_date >= ^today and r.counterpart_date <= ^until))
      )
      |> order_by([r], asc: r.requester_date)
      |> preload(^@preloads)
      |> Repo.all()

    %{
      waiting_atasan_stale:
        Repo.aggregate(
          from(r in Request,
            where: r.status == "menunggu_atasan" and r.updated_at < ^stale_cutoff
          ),
          :count
        ),
      waiting_atasan:
        Repo.aggregate(from(r in Request, where: r.status == "menunggu_atasan"), :count),
      open_offers:
        Repo.aggregate(from(r in Request, where: r.status == "tawaran_terbuka"), :count),
      approved_soon: approved_soon,
      approved_soon_count: length(approved_soon)
    }
  end

  @doc "Baris laporan export (tanpa alasan apa pun, §12)."
  def report_entries(filters) do
    list_hr(%{
      status: filters[:status],
      department_id: filters[:department_id],
      date_from: filters[:date_from],
      date_to: filters[:date_to]
    })
  end

  ## Pratinjau & pengajuan

  @doc """
  Pratinjau pemeriksaan §5 sebelum kirim (tunjuk rekan): shift
  asal kedua pihak + peringatan, atau daftar tolak keras.
  """
  def preview(%User{} = user, attrs, opts \\ []) do
    with %Employee{} = requester <- employee_for_user(user) || {:error, :no_employee},
         {:ok, counterpart_id} <- parse_id(attr(attrs, :counterpart_id)),
         %Employee{} = counterpart <- Repo.get(Employee, counterpart_id) || {:error, :not_found},
         {:ok, kind} <- parse_kind(attr(attrs, :kind)),
         {:ok, requester_date} <- parse_date(attr(attrs, :requester_date)),
         {:ok, counterpart_date} <-
           counterpart_date_for(kind, requester_date, attr(attrs, :counterpart_date)) do
      case validate_pair(requester, counterpart, kind, requester_date, counterpart_date, opts) do
        {:ok, info} -> {:ok, info}
        {:error, messages} -> {:error, {:validation, messages}}
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Ajukan tukar tunjuk rekan. Pelaku selalu karyawan akun sendiri."
  def create_request(%User{} = user, attrs, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with %Employee{} = requester <- employee_for_user(user) || {:error, :no_employee},
         {:ok, counterpart_id} <- parse_id(attr(attrs, :counterpart_id)),
         %Employee{} = counterpart <- Repo.get(Employee, counterpart_id) || {:error, :not_found},
         {:ok, kind} <- parse_kind(attr(attrs, :kind)),
         {:ok, requester_date} <- parse_date(attr(attrs, :requester_date)),
         {:ok, counterpart_date} <-
           counterpart_date_for(kind, requester_date, attr(attrs, :counterpart_date)),
         {:ok, reason} <- parse_reason(attr(attrs, :reason), 255) do
      transact(fn ->
        # Kunci baris karyawan kedua pihak supaya dua pengajuan
        # bersamaan terserialisasi sebelum cek slot.
        lock_employees([requester.id, counterpart.id])

        case validate_pair(requester, counterpart, kind, requester_date, counterpart_date,
               now: now
             ) do
          {:error, messages} ->
            {:error, {:validation, messages}}

          {:ok, info} ->
            attrs =
              Map.merge(
                %{
                  requester_id: requester.id,
                  counterpart_id: counterpart.id,
                  mode: "tunjuk",
                  kind: kind,
                  accepted_kinds: [],
                  requester_date: requester_date,
                  counterpart_date: counterpart_date,
                  requester_shift_id: info.requester_shift.id,
                  counterpart_shift_id: info.counterpart_shift.id,
                  reason: reason,
                  status: "menunggu_rekan",
                  warnings: info.warnings,
                  expires_at: info.expires_at
                },
                approver_attrs(info.requester, info.counterpart)
              )

            with {:ok, request} <- insert_request(attrs),
                 :ok <- insert_slots(request, slot_pairs(request)) do
              insert_history!(
                request,
                user,
                requester,
                "karyawan",
                "diajukan",
                nil,
                request.status,
                reason,
                nil
              )

              notify_employee_party(
                request,
                counterpart.id,
                "shift_swap_requested",
                "Permintaan tukar shift masuk",
                "#{info.requester.name} mengajak tukar shift: #{summary_text(request)}.",
                user.id,
                "requested",
                "/tukar-shift"
              )

              {:ok, preload_request(request)}
            end
        end
      end)
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Pasang tawaran papan terbuka (maks #{3} bersamaan). Alasan tidak tampil di papan."
  def create_offer(%User{} = user, attrs, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with %Employee{} = requester <- employee_for_user(user) || {:error, :no_employee},
         {:ok, requester_date} <- parse_date(attr(attrs, :requester_date)),
         {:ok, accepted_kinds} <- parse_accepted_kinds(attr(attrs, :accepted_kinds)),
         {:ok, reason} <- parse_reason(attr(attrs, :reason), 255) do
      transact(fn ->
        lock_employees([requester.id])

        case validate_offer_side(requester, requester_date, now) do
          {:error, messages} ->
            {:error, {:validation, messages}}

          {:ok, info} ->
            attrs = %{
              requester_id: requester.id,
              counterpart_id: nil,
              mode: "tawaran",
              kind: nil,
              accepted_kinds: accepted_kinds,
              requester_date: requester_date,
              counterpart_date: nil,
              requester_shift_id: info.requester_shift.id,
              counterpart_shift_id: nil,
              reason: reason,
              status: "tawaran_terbuka",
              warnings: [],
              expires_at: info.expires_at
            }

            with {:ok, request} <- insert_request(attrs),
                 :ok <- insert_slots(request, [{requester.id, requester_date}]) do
              insert_history!(
                request,
                user,
                requester,
                "karyawan",
                "tawaran_dipasang",
                nil,
                request.status,
                reason,
                nil
              )

              {:ok, preload_request(request)}
            end
        end
      end)
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Klaim tawaran papan: pemeriksaan §5 penuh + kunci tawaran
  atomik. Klaim bersamaan kedua menerima pesan sudah diambil.
  Sesudah terklaim langsung menunggu atasan (pengklaim dianggap
  setuju dengan mengklaim).
  """
  def claim_offer(%User{} = user, request_id, attrs, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with %Employee{} = claimant <- employee_for_user(user) || {:error, :no_employee},
         {:ok, id} <- parse_id(request_id) do
      transact(fn ->
        case lock_request(id) do
          nil ->
            {:error, :not_found}

          %Request{status: status} when status != "tawaran_terbuka" ->
            {:error, :offer_taken}

          %Request{} = request ->
            cond do
              request.requester_id == claimant.id ->
                {:error, :self_swap}

              DateTime.compare(request.expires_at, now) != :gt ->
                expire_request!(request, "batas waktu", now)
                {:ok, {:expired, preload_request(request)}}

              true ->
                claim_locked(user, claimant, request, attrs, now)
            end
        end
      end)
      |> unwrap_expired()
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp claim_locked(user, claimant, request, attrs, now) do
    requester = Repo.get!(Employee, request.requester_id)

    with {:ok, kind} <- parse_kind(attr(attrs, :kind) || hd(request.accepted_kinds ++ ["shift"])),
         :ok <- ensure_kind_accepted(request, kind),
         {:ok, counterpart_date} <-
           counterpart_date_for(kind, request.requester_date, attr(attrs, :counterpart_date)) do
      lock_employees([requester.id, claimant.id])

      case validate_pair(requester, claimant, kind, request.requester_date, counterpart_date,
             now: now,
             exclude_request_id: request.id
           ) do
        {:error, messages} ->
          {:error, {:validation, messages}}

        {:ok, info} ->
          # Snapshot shift pengaju harus masih sama seperti saat
          # tawaran dipasang; berubah = tawaran kedaluwarsa.
          if info.requester_shift.id != request.requester_shift_id do
            expire_request!(request, "jadwal berubah", now)
            {:ok, {:expired, preload_request(request)}}
          else
            update_attrs =
              Map.merge(
                %{
                  counterpart_id: claimant.id,
                  kind: kind,
                  counterpart_date: counterpart_date,
                  counterpart_shift_id: info.counterpart_shift.id,
                  status: "menunggu_atasan",
                  counterpart_decision: "disetujui",
                  counterpart_decided_at: now,
                  warnings: info.warnings,
                  expires_at: info.expires_at
                },
                approver_attrs(info.requester, info.counterpart)
              )

            with {:ok, request} <- update_request(request, update_attrs),
                 :ok <- insert_slots(request, claim_slot_pairs(request)) do
              insert_history!(
                request,
                user,
                claimant,
                "karyawan",
                "tawaran_diklaim",
                "tawaran_terbuka",
                "menunggu_atasan",
                nil,
                nil
              )

              notify_employee_party(
                request,
                requester.id,
                "shift_swap_offer_claimed",
                "Tawaran tukar shift diklaim",
                "#{info.counterpart.name} mengklaim tawaran Anda: #{summary_text(request)}.",
                user.id,
                "claimed",
                "/tukar-shift"
              )

              notify_pending_approvers(request, user.id)
              {:ok, preload_request(request)}
            end
          end
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_kind_accepted(request, kind) do
    if kind in request.accepted_kinds, do: :ok, else: {:error, :kind_not_accepted}
  end

  ## Keputusan rekan

  @doc "Rekan ditunjuk setuju/menolak. Penolakan alasan opsional terlihat pengaju."
  def counterpart_decide(%User{} = user, request_id, decision, reason \\ nil, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with %Employee{} = employee <- employee_for_user(user) || {:error, :no_employee},
         {:ok, id} <- parse_id(request_id),
         {:ok, reason} <- parse_reason(reason, 500) do
      transact(fn ->
        case lock_request(id) do
          nil ->
            {:error, :not_found}

          %Request{} = request ->
            cond do
              request.counterpart_id != employee.id ->
                {:error, :unauthorized}

              request.status != "menunggu_rekan" ->
                {:error, :already_decided}

              decision not in ["setuju", "tolak"] ->
                {:error, :invalid_decision}

              DateTime.compare(request.expires_at, now) != :gt ->
                expire_request!(request, "batas waktu", now)
                {:ok, {:expired, preload_request(request)}}

              decision == "tolak" ->
                {:ok, request} =
                  update_request(request, %{
                    status: "ditolak_rekan",
                    counterpart_decision: "ditolak",
                    counterpart_decided_at: now,
                    counterpart_rejection_reason: reason,
                    decided_at: now
                  })

                deactivate_slots(request)

                insert_history!(
                  request,
                  user,
                  employee,
                  "karyawan",
                  "rekan_menolak",
                  "menunggu_rekan",
                  "ditolak_rekan",
                  reason,
                  nil
                )

                notify_employee_party(
                  request,
                  request.requester_id,
                  "shift_swap_counterpart_rejected",
                  "Permintaan tukar shift ditolak rekan",
                  "#{employee.name} menolak permintaan tukar shift: #{summary_text(request)}.",
                  user.id,
                  "counterpart_rejected",
                  "/tukar-shift"
                )

                {:ok, preload_request(request)}

              true ->
                case recheck(request, now) do
                  {:schedule_changed, _messages} ->
                    expire_request!(request, "jadwal berubah", now)
                    {:ok, {:expired, preload_request(request)}}

                  {:error, messages} ->
                    {:error, {:validation, messages}}

                  {:ok, info} ->
                    {:ok, request} =
                      update_request(request, %{
                        status: "menunggu_atasan",
                        counterpart_decision: "disetujui",
                        counterpart_decided_at: now,
                        warnings: info.warnings,
                        expires_at: info.expires_at
                      })

                    insert_history!(
                      request,
                      user,
                      employee,
                      "karyawan",
                      "rekan_setuju",
                      "menunggu_rekan",
                      "menunggu_atasan",
                      nil,
                      nil
                    )

                    notify_employee_party(
                      request,
                      request.requester_id,
                      "shift_swap_counterpart_approved",
                      "Rekan setuju tukar shift",
                      "#{employee.name} setuju; menunggu penilaian atasan: #{summary_text(request)}.",
                      user.id,
                      "counterpart_approved",
                      "/tukar-shift"
                    )

                    notify_pending_approvers(request, user.id)
                    {:ok, preload_request(request)}
                end
            end
        end
      end)
      |> unwrap_expired()
    else
      {:error, reason} -> {:error, reason}
    end
  end

  ## Keputusan atasan penilai / HR jalur tanpa atasan

  @doc """
  Atasan penilai (atau HR pada slot HR) menyetujui/menolak.
  Penolakan beralasan wajib; peringatan wajib dikonfirmasi
  eksplisit (`confirm_warnings`). Persetujuan terakhir
  menjalankan efek penugasan atomik dalam transaksi yang sama.
  HR tidak menyetujui menggantikan atasan di luar slot HR.
  """
  def approver_decide(%User{} = user, request_id, decision, attrs \\ %{}, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())
    reason = attr(attrs, :reason)
    confirm? = attr(attrs, :confirm_warnings) in [true, "true", "on"]

    with {:ok, id} <- parse_id(request_id),
         {:ok, reason} <- parse_reason(reason, 500) do
      transact(fn ->
        case lock_request(id) do
          nil ->
            {:error, :not_found}

          %Request{} = request ->
            employee = employee_for_user(user)
            slot = approver_slot_for(user, employee, request)

            cond do
              request.status != "menunggu_atasan" ->
                {:error, :already_decided}

              decision not in ["setuju", "tolak"] ->
                {:error, :invalid_decision}

              is_nil(slot) ->
                {:error, :unauthorized}

              DateTime.compare(request.expires_at, now) != :gt ->
                expire_request!(request, "batas waktu", now)
                {:ok, {:expired, preload_request(request)}}

              decision == "tolak" and is_nil(reason) ->
                {:error, :reason_required}

              decision == "tolak" ->
                approver_reject(user, employee, request, slot, reason, now)

              true ->
                approver_approve(user, employee, request, slot, confirm?, now)
            end
        end
      end)
      |> unwrap_expired()
    else
      {:error, reason} -> {:error, reason}
    end
  end

  # Slot yang boleh dinilai user ini; persetujuan diri terblokir
  # di semua tahap (pihak tidak pernah menilai pengajuannya).
  defp approver_slot_for(user, employee, request) do
    employee_id = employee && employee.id

    if party?(employee_id, request) do
      nil
    else
      slots = Request.approver_slots(request) |> Enum.filter(&is_nil(&1.decision))

      Enum.find(slots, &(&1.employee_id && &1.employee_id == employee_id)) ||
        if(can_manage?(user), do: Enum.find(slots, & &1.is_hr), else: nil)
    end
  end

  defp approver_reject(user, employee, request, slot, reason, now) do
    actor_kind = if slot.is_hr, do: "hr", else: "karyawan"

    update_attrs =
      slot_decision_attrs(slot.slot, "ditolak", user.id, now, reason, false)
      |> Map.merge(%{status: "ditolak_atasan", decided_at: now})

    {:ok, request} = update_request(request, update_attrs)
    deactivate_slots(request)

    insert_history!(
      request,
      user,
      employee,
      actor_kind,
      "atasan_menolak",
      "menunggu_atasan",
      "ditolak_atasan",
      reason,
      nil
    )

    notify_parties(
      request,
      "shift_swap_rejected",
      "Tukar shift ditolak atasan/HR",
      "Pengajuan tukar shift ditolak penilai: #{summary_text(request)}.",
      user.id,
      "approver_rejected"
    )

    notify_hr(
      request,
      "shift_swap_rejected",
      "Tukar shift ditolak atasan/HR",
      "Pengajuan tukar shift ditolak penilai: #{summary_text(request)}.",
      user.id,
      "approver_rejected"
    )

    {:ok, preload_request(request)}
  end

  defp approver_approve(user, employee, request, slot, confirm?, now) do
    case recheck(request, now) do
      {:schedule_changed, _messages} ->
        expire_request!(request, "jadwal berubah", now)
        {:ok, {:expired, preload_request(request)}}

      {:error, messages} ->
        {:error, {:validation, messages}}

      {:ok, info} ->
        if info.warnings != [] and not confirm? do
          {:error, :warnings_not_confirmed}
        else
          actor_kind = if slot.is_hr, do: "hr", else: "karyawan"

          update_attrs =
            slot_decision_attrs(slot.slot, "disetujui", user.id, now, nil, info.warnings != [])
            |> Map.merge(%{warnings: info.warnings, expires_at: info.expires_at})

          {:ok, request} = update_request(request, update_attrs)

          insert_history!(
            request,
            user,
            employee,
            actor_kind,
            "atasan_setuju",
            "menunggu_atasan",
            "menunggu_atasan",
            nil,
            if(info.warnings != [],
              do: "Peringatan dikonfirmasi: " <> warning_text(info.warnings)
            )
          )

          if all_approvers_approved?(request) do
            finalize_approval(user, employee, request, info, now)
          else
            notify_pending_approvers(request, user.id)
            {:ok, preload_request(request)}
          end
        end
    end
  end

  defp all_approvers_approved?(request) do
    slots = Request.approver_slots(request)
    slots != [] and Enum.all?(slots, &(&1.decision == "disetujui"))
  end

  defp finalize_approval(user, employee, request, info, now) do
    case apply_swap(request, info) do
      :ok ->
        {:ok, request} =
          update_request(request, %{
            status: "disetujui",
            approved_at: now,
            decided_at: now,
            confirmed_warnings: info.warnings
          })

        insert_history!(
          request,
          user,
          employee,
          "sistem",
          "disetujui",
          "menunggu_atasan",
          "disetujui",
          nil,
          nil
        )

        notify_parties(
          request,
          "shift_swap_approved",
          "Tukar shift disetujui",
          "Tukar shift disetujui dan jadwal diperbarui: #{summary_text(request)}.",
          user.id,
          "approved"
        )

        notify_hr(
          request,
          "shift_swap_approved",
          "Tukar shift disetujui",
          "Tukar shift disetujui dan jadwal diperbarui: #{summary_text(request)}.",
          user.id,
          "approved"
        )

        {:ok, preload_request(request)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp slot_decision_attrs(1, decision, user_id, now, reason, warnings_confirmed) do
    %{
      approver1_decision: decision,
      approver1_decided_by_id: user_id,
      approver1_decided_at: now,
      approver1_rejection_reason: reason,
      approver1_warnings_confirmed: warnings_confirmed
    }
  end

  defp slot_decision_attrs(2, decision, user_id, now, reason, warnings_confirmed) do
    %{
      approver2_decision: decision,
      approver2_decided_by_id: user_id,
      approver2_decided_at: now,
      approver2_rejection_reason: reason,
      approver2_warnings_confirmed: warnings_confirmed
    }
  end

  ## Pembatalan

  @doc "Pengaju membatalkan sebelum disetujui (termasuk menarik tawaran)."
  def cancel_by_requester(%User{} = user, request_id, reason \\ nil, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with %Employee{} = employee <- employee_for_user(user) || {:error, :no_employee},
         {:ok, id} <- parse_id(request_id),
         {:ok, reason} <- parse_reason(reason, 500) do
      transact(fn ->
        case lock_request(id) do
          nil ->
            {:error, :not_found}

          %Request{} = request ->
            cond do
              request.requester_id != employee.id ->
                {:error, :unauthorized}

              request.status not in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"] ->
                {:error, :already_decided}

              true ->
                from = request.status

                {:ok, request} =
                  update_request(request, %{
                    status: "dibatalkan",
                    cancelled_by_id: user.id,
                    cancelled_at: now,
                    cancellation_reason: reason,
                    decided_at: now
                  })

                deactivate_slots(request)

                insert_history!(
                  request,
                  user,
                  employee,
                  "karyawan",
                  "dibatalkan_pengaju",
                  from,
                  "dibatalkan",
                  reason,
                  nil
                )

                if request.counterpart_id do
                  notify_employee_party(
                    request,
                    request.counterpart_id,
                    "shift_swap_cancelled",
                    "Tukar shift dibatalkan pengaju",
                    "Pengajuan tukar shift dibatalkan pengaju: #{summary_text(request)}.",
                    user.id,
                    "cancelled_requester",
                    "/tukar-shift"
                  )
                end

                notify_approver_employees(
                  request,
                  "shift_swap_cancelled",
                  "Tukar shift dibatalkan pengaju",
                  "Pengajuan tukar shift dibatalkan pengaju: #{summary_text(request)}.",
                  user.id,
                  "cancelled_requester"
                )

                {:ok, preload_request(request)}
            end
        end
      end)
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  HR (`shift_swaps.manage`) membatalkan beralasan wajib. Sesudah
  disetujui hanya sebelum shift hasil tukar paling awal mulai
  dan belum ada absensi tanggal tukar; transaksi kebalikan
  mengembalikan shift asal kedua pihak.
  """
  def hr_cancel(%User{} = user, request_id, reason, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())

    with true <- can_manage?(user) || {:error, :unauthorized},
         {:ok, id} <- parse_id(request_id),
         {:ok, reason} <- parse_reason(reason, 500),
         true <- not is_nil(reason) || {:error, :reason_required} do
      transact(fn ->
        case lock_request(id) do
          nil ->
            {:error, :not_found}

          %Request{} = request ->
            employee = employee_for_user(user)

            cond do
              party?(employee && employee.id, request) ->
                {:error, :unauthorized}

              request.status in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"] ->
                do_hr_cancel(user, employee, request, reason, now, false)

              request.status == "disetujui" ->
                cond do
                  DateTime.compare(now, earliest_result_start(request)) != :lt ->
                    {:error, :already_started}

                  attendance_exists?(request) ->
                    {:error, :attendance_exists}

                  true ->
                    case reverse_swap(request) do
                      :ok -> do_hr_cancel(user, employee, request, reason, now, true)
                      {:error, reason} -> {:error, reason}
                    end
                end

              true ->
                {:error, :already_decided}
            end
        end
      end)
    else
      {:error, reason} -> {:error, reason}
      false -> {:error, :unauthorized}
    end
  end

  defp do_hr_cancel(user, employee, request, reason, now, was_approved?) do
    from = request.status

    {:ok, request} =
      update_request(request, %{
        status: "dibatalkan",
        cancelled_by_id: user.id,
        cancelled_at: now,
        cancellation_reason: reason,
        decided_at: now
      })

    deactivate_slots(request)

    insert_history!(
      request,
      user,
      employee,
      "hr",
      "dibatalkan_hr",
      from,
      "dibatalkan",
      reason,
      nil
    )

    body =
      if was_approved?,
        do:
          "Tukar shift yang disetujui dibatalkan HR dan jadwal dikembalikan: #{summary_text(request)}.",
        else: "Pengajuan tukar shift dibatalkan HR: #{summary_text(request)}."

    notify_parties(
      request,
      "shift_swap_cancelled",
      "Tukar shift dibatalkan HR",
      body,
      user.id,
      "cancelled_hr"
    )

    notify_approver_employees(
      request,
      "shift_swap_cancelled",
      "Tukar shift dibatalkan HR",
      body,
      user.id,
      "cancelled_hr"
    )

    {:ok, preload_request(request)}
  end

  ## Kedaluwarsa, selesai, pengingat H-1 (worker Reminders)

  @doc """
  Jalankan bucket harian tukar shift: kedaluwarsa belum tuntas
  melewati batas 12 jam, `disetujui` lewat tanggal terakhir
  menjadi `selesai` (slot dilepas), pengingat H-1 ke kedua
  pihak. Idempoten lewat status + dedupe key.
  """
  def run_daily(today \\ Attendance.jakarta_today(), now \\ Attendance.utc_now()) do
    %{
      expired: expire_due(now),
      completed: complete_due(today),
      reminders: send_h1_reminders(today)
    }
  end

  def expire_due(now \\ Attendance.utc_now()) do
    ids =
      Repo.all(
        from r in Request,
          where:
            r.status in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"] and
              r.expires_at <= ^now,
          select: r.id
      )

    Enum.count(ids, fn id ->
      case transact(fn ->
             case lock_request(id) do
               %Request{status: status, expires_at: expires_at} = request
               when status in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"] ->
                 if DateTime.compare(expires_at, now) != :gt do
                   expire_request!(request, "batas waktu", now)
                   {:ok, true}
                 else
                   {:ok, false}
                 end

               _ ->
                 {:ok, false}
             end
           end) do
        {:ok, true} -> true
        _ -> false
      end
    end)
  end

  def complete_due(today \\ Attendance.jakarta_today()) do
    ids =
      Repo.all(
        from r in Request,
          where:
            r.status == "disetujui" and r.requester_date < ^today and
              (is_nil(r.counterpart_date) or r.counterpart_date < ^today),
          select: r.id
      )

    Enum.count(ids, fn id ->
      case transact(fn ->
             case lock_request(id) do
               %Request{status: "disetujui"} = request ->
                 {:ok, request} = update_request(request, %{status: "selesai"})
                 deactivate_slots(request)

                 insert_history!(
                   request,
                   nil,
                   nil,
                   "sistem",
                   "selesai",
                   "disetujui",
                   "selesai",
                   nil,
                   nil
                 )

                 {:ok, true}

               _ ->
                 {:ok, false}
             end
           end) do
        {:ok, true} -> true
        _ -> false
      end
    end)
  end

  @doc "Pengingat H-1 tanggal tukar hasil disetujui ke kedua pihak."
  def send_h1_reminders(today \\ Attendance.jakarta_today()) do
    tomorrow = Date.add(today, 1)

    requests =
      Request
      |> where(
        [r],
        r.status == "disetujui" and
          ((r.requester_date == ^tomorrow and
              (is_nil(r.counterpart_date) or r.counterpart_date >= ^tomorrow)) or
             (r.counterpart_date == ^tomorrow and r.requester_date > ^tomorrow))
      )
      |> preload(^@preloads)
      |> Repo.all()
      |> Enum.filter(&(Request.first_date(&1) == tomorrow))

    Enum.reduce(requests, 0, fn request, acc ->
      {:ok, result} =
        Notifications.transact(fn ->
          created =
            notify_parties(
              request,
              "shift_swap_reminder",
              "Pengingat tukar shift besok",
              "Besok jadwal hasil tukar shift berlaku: #{summary_text(request)}. Periksa Shift Saya.",
              nil,
              "reminder:#{tomorrow}"
            )

          {:ok, created}
        end)

      acc + result
    end)
  end

  defp expire_request!(request, reason, now) do
    from = request.status

    {:ok, request} =
      update_request(request, %{
        status: "kedaluwarsa",
        expired_reason: reason,
        decided_at: now
      })

    deactivate_slots(request)
    insert_history!(request, nil, nil, "sistem", "kedaluwarsa", from, "kedaluwarsa", reason, nil)

    body =
      if reason == "jadwal berubah" do
        "Pengajuan tukar shift kedaluwarsa karena jadwal berubah: #{summary_text(request)}. Ajukan ulang dari jadwal terbaru bila masih perlu."
      else
        "Pengajuan tukar shift kedaluwarsa melewati batas persetujuan: #{summary_text(request)}."
      end

    notify_parties(request, "shift_swap_expired", "Tukar shift kedaluwarsa", body, nil, "expired")

    notify_approver_employees(
      request,
      "shift_swap_expired",
      "Tukar shift kedaluwarsa",
      body,
      nil,
      "expired"
    )

    request
  end

  ## Pemeriksaan ulang snapshot (§5.4) + bentrok (§5)

  defp recheck(request, now) do
    requester = Repo.get!(Employee, request.requester_id)
    counterpart = Repo.get!(Employee, request.counterpart_id)

    if snapshot_matches?(request, requester, counterpart) do
      validate_pair(
        requester,
        counterpart,
        request.kind,
        request.requester_date,
        request.counterpart_date,
        now: now,
        exclude_request_id: request.id,
        enforce_submission_window: false
      )
    else
      {:schedule_changed, ["jadwal berubah dari snapshot pengajuan"]}
    end
  end

  defp snapshot_matches?(request, requester, counterpart) do
    cond do
      not requester.active or not counterpart.active ->
        false

      request.kind == "shift" ->
        shift_id_on(requester.id, request.requester_date) == request.requester_shift_id and
          shift_id_on(counterpart.id, request.counterpart_date) ==
            request.counterpart_shift_id

      request.kind == "hari" ->
        shift_id_on(requester.id, request.requester_date) == request.requester_shift_id and
          is_nil(assignment_on(counterpart.id, request.requester_date)) and
          shift_id_on(counterpart.id, request.counterpart_date) ==
            request.counterpart_shift_id and
          is_nil(assignment_on(requester.id, request.counterpart_date))

      true ->
        false
    end
  end

  defp shift_id_on(employee_id, date) do
    case assignment_on(employee_id, date) do
      nil -> nil
      assignment -> assignment.shift_id
    end
  end

  defp assignment_on(employee_id, date) do
    ShiftAssignment
    |> where([a], a.employee_id == ^employee_id)
    |> where([a], a.effective_from <= ^date)
    |> where([a], is_nil(a.effective_until) or a.effective_until >= ^date)
    |> preload([:shift])
    |> Repo.one()
  end

  @doc """
  Pemeriksaan syarat & bentrok §5 (murni baca, dipakai pratinjau
  dan diulang tiap transisi). Mengembalikan info snapshot shift,
  peringatan, dan `expires_at`, atau daftar tolak keras.
  """
  def validate_pair(requester, counterpart, kind, requester_date, counterpart_date, opts \\ []) do
    now = Keyword.get(opts, :now, Attendance.utc_now())
    exclude_request_id = Keyword.get(opts, :exclude_request_id)
    enforce_window? = Keyword.get(opts, :enforce_submission_window, true)
    today = Attendance.jakarta_today(now)

    requester = reload_employee(requester)
    counterpart = reload_employee(counterpart)

    errors = []
    warnings = []

    errors =
      cond do
        requester.id == counterpart.id ->
          ["tidak bisa tukar shift dengan diri sendiri" | errors]

        true ->
          errors
      end

    errors =
      Enum.reduce([requester, counterpart], errors, fn employee, acc ->
        cond do
          not employee.active ->
            ["#{employee.name} sudah tidak aktif" | acc]

          not active_account?(employee) ->
            ["#{employee.name} belum punya akun aktif, tukar dengannya lewat HR manual" | acc]

          true ->
            acc
        end
      end)

    errors =
      if requester.department_id && requester.department_id == counterpart.department_id do
        errors
      else
        ["tukar shift hanya antar karyawan departemen yang sama" | errors]
      end

    warnings =
      if requester.position_id != counterpart.position_id do
        [
          warning(
            "jabatan_berbeda",
            "Jabatan kedua pihak berbeda (#{position_name(requester)} / #{position_name(counterpart)}); kesetaraan keterampilan dinilai atasan."
          )
          | warnings
        ]
      else
        warnings
      end

    dates = Enum.uniq([requester_date, counterpart_date])

    errors =
      Enum.reduce(dates, errors, fn date, acc ->
        cond do
          Date.compare(date, today) != :gt ->
            ["tanggal tukar #{format_date(date)} harus sesudah hari ini" | acc]

          Date.diff(date, today) > max_ahead_days() ->
            [
              "tanggal tukar #{format_date(date)} paling jauh #{max_ahead_days()} hari ke depan"
              | acc
            ]

          true ->
            acc
        end
      end)

    {requester_assignment, counterpart_assignment, errors} =
      assignment_checks(requester, counterpart, kind, requester_date, counterpart_date, errors)

    if errors != [] or is_nil(requester_assignment) or is_nil(counterpart_assignment) do
      {:error, Enum.reverse(Enum.uniq(errors))}
    else
      requester_shift = requester_assignment.shift
      counterpart_shift = counterpart_assignment.shift

      resulting =
        resulting_shifts(
          requester,
          counterpart,
          kind,
          requester_date,
          counterpart_date,
          requester_shift,
          counterpart_shift
        )

      overrides =
        overrides(
          requester,
          counterpart,
          kind,
          requester_date,
          counterpart_date,
          requester_shift,
          counterpart_shift
        )

      earliest_start =
        (Enum.map(resulting, & &1.start_utc) ++
           [
             shift_start_utc(requester_shift, requester_date),
             shift_start_utc(counterpart_shift, counterpart_date)
           ])
        |> Enum.min(DateTime)

      errors =
        if enforce_window? and
             DateTime.compare(
               now,
               DateTime.add(earliest_start, -submit_lead_hours() * 3600, :second)
             ) == :gt do
          [
            "pengajuan paling lambat #{submit_lead_hours()} jam sebelum shift paling awal mulai; tukar mendadak lewat HR mengubah penugasan manual"
            | errors
          ]
        else
          errors
        end

      {errors, warnings} =
        party_date_checks(requester, counterpart, dates, resulting, errors, warnings)

      errors = slot_conflict_errors(requester, counterpart, dates, exclude_request_id, errors)
      {errors, warnings} = rest_gap_checks(resulting, overrides, errors, warnings)

      if errors != [] do
        {:error, Enum.reverse(Enum.uniq(errors))}
      else
        {:ok,
         %{
           requester: requester,
           counterpart: counterpart,
           requester_shift: requester_shift,
           counterpart_shift: counterpart_shift,
           warnings: Enum.reverse(Enum.uniq_by(warnings, & &1["message"])),
           earliest_start: earliest_start,
           expires_at: DateTime.add(earliest_start, -expire_lead_hours() * 3600, :second),
           resulting: resulting
         }}
      end
    end
  end

  defp assignment_checks(
         requester,
         counterpart,
         "shift",
         requester_date,
         counterpart_date,
         errors
       ) do
    requester_assignment = assignment_on(requester.id, requester_date)
    counterpart_assignment = assignment_on(counterpart.id, counterpart_date)

    errors =
      cond do
        is_nil(requester_assignment) ->
          [
            "#{requester.name} tidak punya penugasan shift pada #{format_date(requester_date)}"
            | errors
          ]

        is_nil(counterpart_assignment) ->
          [
            "#{counterpart.name} tidak punya penugasan shift pada #{format_date(counterpart_date)}"
            | errors
          ]

        requester_assignment.shift_id == counterpart_assignment.shift_id ->
          [
            "shift kedua pihak sama (#{requester_assignment.shift.name}), tidak ada yang ditukar"
            | errors
          ]

        true ->
          errors
      end

    errors = production_shift_errors([requester_assignment, counterpart_assignment], errors)
    {requester_assignment, counterpart_assignment, errors}
  end

  defp assignment_checks(requester, counterpart, "hari", requester_date, counterpart_date, errors) do
    requester_assignment = assignment_on(requester.id, requester_date)
    counterpart_assignment = assignment_on(counterpart.id, counterpart_date)
    counterpart_on_requester_date = assignment_on(counterpart.id, requester_date)
    requester_on_counterpart_date = assignment_on(requester.id, counterpart_date)

    errors =
      cond do
        is_nil(requester_assignment) ->
          [
            "#{requester.name} tidak punya penugasan shift pada #{format_date(requester_date)}"
            | errors
          ]

        is_nil(counterpart_assignment) ->
          [
            "#{counterpart.name} tidak punya penugasan shift pada #{format_date(counterpart_date)}"
            | errors
          ]

        not is_nil(counterpart_on_requester_date) ->
          [
            "#{counterpart.name} sudah terjadwal #{counterpart_on_requester_date.shift.name} pada #{format_date(requester_date)}; tukar hari hanya bila pihak pengganti kosong/libur pada tanggal yang digantikan"
            | errors
          ]

        not is_nil(requester_on_counterpart_date) ->
          [
            "#{requester.name} sudah terjadwal #{requester_on_counterpart_date.shift.name} pada #{format_date(counterpart_date)}; tukar hari hanya bila pihak pengganti kosong/libur pada tanggal yang digantikan"
            | errors
          ]

        true ->
          errors
      end

    errors = production_shift_errors([requester_assignment, counterpart_assignment], errors)
    {requester_assignment, counterpart_assignment, errors}
  end

  defp production_shift_errors(assignments, errors) do
    Enum.reduce(assignments, errors, fn
      nil, acc ->
        acc

      %{shift: shift}, acc ->
        if shift.kind == "produksi" and shift.start_time && shift.end_time do
          acc
        else
          [
            "shift #{shift.name} bukan shift produksi berjam jelas; jam non-shift masih TBD (OI-02)"
            | acc
          ]
        end
    end)
  end

  defp resulting_shifts(
         requester,
         counterpart,
         "shift",
         date,
         _counterpart_date,
         requester_shift,
         counterpart_shift
       ) do
    [
      resulting(requester, date, counterpart_shift),
      resulting(counterpart, date, requester_shift)
    ]
  end

  defp resulting_shifts(
         requester,
         counterpart,
         "hari",
         requester_date,
         counterpart_date,
         requester_shift,
         counterpart_shift
       ) do
    [
      resulting(counterpart, requester_date, requester_shift),
      resulting(requester, counterpart_date, counterpart_shift)
    ]
  end

  defp resulting(employee, date, shift) do
    {start_jkt, end_jkt} = shift_window_jakarta(shift, date)

    %{
      employee: employee,
      date: date,
      shift: shift,
      start_jkt: start_jkt,
      end_jkt: end_jkt,
      start_utc: Attendance.jakarta_to_utc(start_jkt),
      end_utc: Attendance.jakarta_to_utc(end_jkt)
    }
  end

  defp overrides(requester, counterpart, "shift", date, _cd, requester_shift, counterpart_shift) do
    %{
      {requester.id, date} => counterpart_shift,
      {counterpart.id, date} => requester_shift
    }
  end

  defp overrides(
         requester,
         counterpart,
         "hari",
         requester_date,
         counterpart_date,
         requester_shift,
         counterpart_shift
       ) do
    %{
      {requester.id, requester_date} => nil,
      {counterpart.id, requester_date} => requester_shift,
      {counterpart.id, counterpart_date} => nil,
      {requester.id, counterpart_date} => counterpart_shift
    }
  end

  defp party_date_checks(requester, counterpart, dates, resulting, errors, warnings) do
    Enum.reduce([requester, counterpart], {errors, warnings}, fn employee, {errors, warnings} ->
      errors =
        Enum.reduce(dates, errors, fn date, acc ->
          acc
          |> contract_error(employee, date)
          |> offboarding_error(employee, date)
          |> attendance_error(employee, date)
          |> approved_leave_error(employee, date)
        end)

      warnings =
        Enum.reduce(dates, warnings, fn date, acc ->
          if pending_leave?(employee.id, date) do
            [
              warning(
                "cuti_menunggu",
                "#{employee.name} punya cuti/izin menunggu persetujuan mencakup #{format_date(date)}."
              )
              | acc
            ]
          else
            acc
          end
        end)

      my_resulting = Enum.filter(resulting, &(&1.employee.id == employee.id))

      Enum.reduce(my_resulting, {errors, warnings}, fn result, {errors, warnings} ->
        errors =
          if overtime_overlap?(employee.id, result, "disetujui") do
            [
              "#{employee.name} punya lembur disetujui tumpang tindih shift hasil tukar #{format_date(result.date)}; lembur harus dibatalkan/diajukan ulang lebih dulu"
              | errors
            ]
          else
            errors
          end

        warnings =
          if overtime_overlap?(employee.id, result, "menunggu") do
            [
              warning(
                "lembur_menunggu",
                "#{employee.name} punya lembur menunggu persetujuan tumpang tindih shift hasil tukar #{format_date(result.date)}."
              )
              | warnings
            ]
          else
            warnings
          end

        warnings =
          if training_overlap?(employee.id, result) do
            [
              warning(
                "pelatihan_bentrok",
                "#{employee.name} terdaftar sesi pelatihan tumpang tindih shift hasil tukar #{format_date(result.date)}."
              )
              | warnings
            ]
          else
            warnings
          end

        {errors, warnings}
      end)
    end)
  end

  defp contract_error(errors, employee, date) do
    if employee.contract_until && Date.compare(employee.contract_until, date) == :lt do
      [
        "kontrak #{employee.name} berakhir #{format_date(employee.contract_until)}, sebelum tanggal tukar #{format_date(date)}"
        | errors
      ]
    else
      errors
    end
  end

  defp offboarding_error(errors, employee, date) do
    exists? =
      Repo.exists?(
        from o in EmployeeOffboarding,
          where:
            o.employee_id == ^employee.id and o.status == "berjalan" and
              o.effective_on < ^date
      )

    if exists? do
      [
        "#{employee.name} sedang offboarding dengan hari terakhir sebelum #{format_date(date)}"
        | errors
      ]
    else
      errors
    end
  end

  defp attendance_error(errors, employee, date) do
    if Repo.exists?(
         from a in AttendanceRecord,
           where: a.employee_id == ^employee.id and a.attendance_date == ^date
       ) do
      ["#{employee.name} sudah ada absensi tercatat pada #{format_date(date)}" | errors]
    else
      errors
    end
  end

  defp approved_leave_error(errors, employee, date) do
    if leave_covering?(employee.id, date, ["disetujui"]) do
      ["#{employee.name} punya cuti/izin disetujui mencakup #{format_date(date)}" | errors]
    else
      errors
    end
  end

  defp pending_leave?(employee_id, date),
    do: leave_covering?(employee_id, date, ["menunggu_atasan", "menunggu_hr"])

  defp leave_covering?(employee_id, date, statuses) do
    Repo.exists?(
      from l in LeaveRequest,
        where:
          l.employee_id == ^employee_id and l.status in ^statuses and
            l.start_date <= ^date and l.end_date >= ^date
    )
  end

  defp overtime_overlap?(employee_id, result, "disetujui") do
    Repo.exists?(
      from o in OvertimeRequest,
        where:
          o.employee_id == ^employee_id and o.status == "disetujui" and
            o.planned_start_at < ^result.end_utc and o.planned_end_at > ^result.start_utc
    )
  end

  defp overtime_overlap?(employee_id, result, "menunggu") do
    Repo.exists?(
      from o in OvertimeRequest,
        where:
          o.employee_id == ^employee_id and
            o.status in ["menunggu_atasan", "menunggu_hr"] and
            o.planned_start_at < ^result.end_utc and o.planned_end_at > ^result.start_utc
    )
  end

  defp training_overlap?(employee_id, result) do
    Repo.exists?(
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        where:
          p.employee_id == ^employee_id and p.status in ["terdaftar", "hadir"] and
            s.status == "terjadwal" and s.starts_at < ^result.end_utc and
            s.ends_at > ^result.start_utc
    )
  end

  defp slot_conflict_errors(requester, counterpart, dates, exclude_request_id, errors) do
    employee_ids = [requester.id, counterpart.id]

    query =
      from s in Slot,
        where: s.active == true and s.employee_id in ^employee_ids and s.date in ^dates

    query =
      if exclude_request_id,
        do: where(query, [s], s.request_id != ^exclude_request_id),
        else: query

    if Repo.exists?(query) do
      ["salah satu pihak sudah punya pengajuan tukar aktif pada tanggal yang sama" | errors]
    else
      errors
    end
  end

  defp rest_gap_checks(resulting, overrides, errors, warnings) do
    Enum.reduce(resulting, {errors, warnings}, fn result, {errors, warnings} ->
      gaps = [
        gap_before(result, overrides),
        gap_after(result, overrides)
      ]

      Enum.reduce(gaps, {errors, warnings}, fn
        nil, acc ->
          acc

        minutes, {errors, warnings} ->
          cond do
            minutes < rest_hard_hours() * 60 ->
              {
                [
                  "jeda istirahat #{result.employee.name} hanya #{format_gap(minutes)} di sekitar shift hasil tukar #{format_date(result.date)} (minimum #{rest_hard_hours()} jam)"
                  | errors
                ],
                warnings
              }

            minutes < rest_warn_hours() * 60 ->
              {
                errors,
                [
                  warning(
                    "jeda_istirahat",
                    "Jeda istirahat #{result.employee.name} #{format_gap(minutes)} di sekitar shift hasil tukar #{format_date(result.date)} (di bawah #{rest_warn_hours()} jam)."
                  )
                  | warnings
                ]
              }

            true ->
              {errors, warnings}
          end
      end)
    end)
  end

  defp gap_before(result, overrides) do
    previous_date = Date.add(result.date, -1)

    case hypothetical_shift(result.employee.id, previous_date, overrides) do
      nil ->
        nil

      shift ->
        {_start, finish} = shift_window_jakarta(shift, previous_date)
        NaiveDateTime.diff(result.start_jkt, finish, :minute)
    end
  end

  defp gap_after(result, overrides) do
    next_date = Date.add(result.date, 1)

    case hypothetical_shift(result.employee.id, next_date, overrides) do
      nil ->
        nil

      shift ->
        {start, _finish} = shift_window_jakarta(shift, next_date)
        NaiveDateTime.diff(start, result.end_jkt, :minute)
    end
  end

  defp hypothetical_shift(employee_id, date, overrides) do
    case Map.fetch(overrides, {employee_id, date}) do
      {:ok, shift} -> shift
      :error -> assignment_on(employee_id, date) |> then(&(&1 && &1.shift))
    end
  end

  defp format_gap(minutes) when minutes < 0, do: "#{minutes} menit (tumpang tindih)"

  defp format_gap(minutes) do
    hours = div(minutes, 60)
    rest = rem(minutes, 60)
    if rest == 0, do: "#{hours} jam", else: "#{hours} jam #{rest} menit"
  end

  defp validate_offer_side(requester, requester_date, now) do
    requester = reload_employee(requester)
    today = Attendance.jakarta_today(now)
    assignment = assignment_on(requester.id, requester_date)

    open_count =
      Repo.aggregate(
        from(r in Request,
          where: r.requester_id == ^requester.id and r.status == "tawaran_terbuka"
        ),
        :count
      )

    errors = []
    errors = if requester.active, do: errors, else: ["karyawan sudah tidak aktif" | errors]

    errors =
      if active_account?(requester),
        do: errors,
        else: ["akun belum aktif" | errors]

    errors =
      cond do
        Date.compare(requester_date, today) != :gt ->
          ["tanggal tukar harus sesudah hari ini" | errors]

        Date.diff(requester_date, today) > max_ahead_days() ->
          ["tanggal tukar paling jauh #{max_ahead_days()} hari ke depan" | errors]

        true ->
          errors
      end

    errors =
      if open_count >= max_open_offers() do
        ["maks #{max_open_offers()} tawaran terbuka bersamaan per karyawan" | errors]
      else
        errors
      end

    errors =
      cond do
        is_nil(assignment) ->
          ["Anda tidak punya penugasan shift pada #{format_date(requester_date)}" | errors]

        assignment.shift.kind != "produksi" or is_nil(assignment.shift.start_time) ->
          ["shift bukan produksi berjam jelas; jam non-shift masih TBD (OI-02)" | errors]

        true ->
          errors
      end

    errors =
      if errors == [] do
        start = shift_start_utc(assignment.shift, requester_date)

        if DateTime.compare(now, DateTime.add(start, -submit_lead_hours() * 3600, :second)) == :gt do
          [
            "tawaran paling lambat #{submit_lead_hours()} jam sebelum shift mulai"
            | errors
          ]
        else
          errors
        end
      else
        errors
      end

    errors =
      errors
      |> contract_error(requester, requester_date)
      |> offboarding_error(requester, requester_date)
      |> attendance_error(requester, requester_date)
      |> approved_leave_error(requester, requester_date)

    errors =
      if Repo.exists?(
           from s in Slot,
             where:
               s.active == true and s.employee_id == ^requester.id and
                 s.date == ^requester_date
         ) do
        ["Anda sudah punya pengajuan tukar aktif pada tanggal itu" | errors]
      else
        errors
      end

    if errors != [] do
      {:error, Enum.reverse(Enum.uniq(errors))}
    else
      start = shift_start_utc(assignment.shift, requester_date)

      {:ok,
       %{
         requester: requester,
         requester_shift: assignment.shift,
         expires_at: DateTime.add(start, -expire_lead_hours() * 3600, :second)
       }}
    end
  end

  ## Atasan penilai snapshot (§4.2)

  defp approver_attrs(requester, counterpart) do
    slots =
      []
      |> add_approver_slot(requester.supervisor_id, requester, counterpart, true)
      |> add_approver_slot(counterpart.supervisor_id, requester, counterpart, false)
      |> Enum.uniq()
      |> Enum.take(2)

    case slots do
      [first] ->
        Map.merge(slot_attrs(1, first), slot_attrs(2, nil))

      [first, second] ->
        Map.merge(slot_attrs(1, first), slot_attrs(2, second))

      [] ->
        Map.merge(slot_attrs(1, :hr), slot_attrs(2, nil))
    end
  end

  # Pengaju tanpa atasan -> HR. Atasan yang adalah pihak sendiri
  # tidak menilai -> HR. Rekan tanpa atasan tidak menambah slot.
  defp add_approver_slot(slots, supervisor_id, requester, counterpart, requester_side?) do
    cond do
      is_nil(supervisor_id) and requester_side? -> slots ++ [:hr]
      is_nil(supervisor_id) -> slots
      supervisor_id in [requester.id, counterpart.id] -> slots ++ [:hr]
      true -> slots ++ [supervisor_id]
    end
  end

  defp slot_attrs(1, :hr), do: %{approver1_employee_id: nil, approver1_is_hr: true}
  defp slot_attrs(1, nil), do: %{approver1_employee_id: nil, approver1_is_hr: false}
  defp slot_attrs(1, id), do: %{approver1_employee_id: id, approver1_is_hr: false}
  defp slot_attrs(2, :hr), do: %{approver2_employee_id: nil, approver2_is_hr: true}
  defp slot_attrs(2, nil), do: %{approver2_employee_id: nil, approver2_is_hr: false}
  defp slot_attrs(2, id), do: %{approver2_employee_id: id, approver2_is_hr: false}

  ## Efek penugasan atomik (§6) + kebalikan (§8)

  defp apply_swap(request, info) do
    transformations =
      case request.kind do
        "shift" ->
          [
            {request.requester_id, request.requester_date, request.counterpart_shift_id,
             info.counterpart.name},
            {request.counterpart_id, request.counterpart_date, request.requester_shift_id,
             info.requester.name}
          ]

        "hari" ->
          [
            {request.requester_id, request.requester_date, nil, info.counterpart.name},
            {request.counterpart_id, request.requester_date, request.requester_shift_id,
             info.requester.name},
            {request.counterpart_id, request.counterpart_date, nil, info.requester.name},
            {request.requester_id, request.counterpart_date, request.counterpart_shift_id,
             info.counterpart.name}
          ]
      end

    Enum.each(sort_transformations(transformations), fn {employee_id, date, shift_id, other} ->
      set_day!(
        employee_id,
        date,
        shift_id,
        request.id,
        "Tukar shift ##{request.id} dengan #{other}"
      )
    end)

    :ok
  rescue
    e in Ecto.ConstraintError -> {:error, {:validation, [Exception.message(e)]}}
  end

  defp reverse_swap(request) do
    # Keadaan hasil tukar harus masih persis: segmen satu hari
    # berpenanda untuk sisi yang bekerja, celah untuk sisi libur.
    # Jadwal yang sudah diubah HR sesudahnya tidak ditimpa diam-diam.
    applied =
      case request.kind do
        "shift" ->
          [
            {request.requester_id, request.requester_date, request.counterpart_shift_id},
            {request.counterpart_id, request.counterpart_date, request.requester_shift_id}
          ]

        "hari" ->
          [
            {request.requester_id, request.requester_date, nil},
            {request.counterpart_id, request.requester_date, request.requester_shift_id},
            {request.counterpart_id, request.counterpart_date, nil},
            {request.requester_id, request.counterpart_date, request.counterpart_shift_id}
          ]
      end

    intact? =
      Enum.all?(applied, fn {employee_id, date, shift_id} ->
        case {assignment_on(employee_id, date), shift_id} do
          {nil, nil} ->
            true

          {%ShiftAssignment{} = assignment, shift_id} when is_integer(shift_id) ->
            assignment.shift_id == shift_id and assignment.swap_request_id == request.id and
              assignment.effective_from == date and assignment.effective_until == date

          _ ->
            false
        end
      end)

    if intact? do
      transformations =
        case request.kind do
          "shift" ->
            [
              {request.requester_id, request.requester_date, request.requester_shift_id},
              {request.counterpart_id, request.counterpart_date, request.counterpart_shift_id}
            ]

          "hari" ->
            [
              {request.requester_id, request.requester_date, request.requester_shift_id},
              {request.counterpart_id, request.requester_date, nil},
              {request.counterpart_id, request.counterpart_date, request.counterpart_shift_id},
              {request.requester_id, request.counterpart_date, nil}
            ]
        end

      Enum.each(sort_transformations(transformations), fn {employee_id, date, shift_id} ->
        set_day!(employee_id, date, shift_id, nil, "Pembatalan tukar shift ##{request.id}")
      end)

      :ok
    else
      {:error, :schedule_changed_cancel}
    end
  rescue
    e in Ecto.ConstraintError -> {:error, {:validation, [Exception.message(e)]}}
  end

  defp sort_transformations(transformations) do
    Enum.sort_by(transformations, fn transformation ->
      {elem(transformation, 0), Date.to_erl(elem(transformation, 1))}
    end)
  end

  # Pecah penugasan periode untuk satu hari: segmen sebelum /
  # hari itu (shift baru atau celah) / sesudah, catatan asal
  # dipertahankan di segmen sebelum-sesudah. Baris lama diubah
  # dulu supaya exclusion constraint tidak dilanggar urutan tulis.
  defp set_day!(employee_id, date, new_shift_id, swap_request_id, note) do
    current =
      ShiftAssignment
      |> where([a], a.employee_id == ^employee_id)
      |> where([a], a.effective_from <= ^date)
      |> where([a], is_nil(a.effective_until) or a.effective_until >= ^date)
      |> lock("FOR UPDATE")
      |> Repo.one()

    note = String.slice(note, 0, 255)

    case current do
      nil ->
        if new_shift_id do
          insert_segment!(employee_id, new_shift_id, date, date, note, swap_request_id)
        end

      %ShiftAssignment{} = assignment ->
        before? = Date.compare(assignment.effective_from, date) == :lt

        after? =
          is_nil(assignment.effective_until) or
            Date.compare(assignment.effective_until, date) == :gt

        cond do
          before? and after? ->
            update_assignment!(assignment, %{effective_until: Date.add(date, -1)})

            if new_shift_id do
              insert_segment!(employee_id, new_shift_id, date, date, note, swap_request_id)
            end

            insert_segment!(
              employee_id,
              assignment.shift_id,
              Date.add(date, 1),
              assignment.effective_until,
              assignment.note,
              assignment.swap_request_id
            )

          before? ->
            update_assignment!(assignment, %{effective_until: Date.add(date, -1)})

            if new_shift_id do
              insert_segment!(employee_id, new_shift_id, date, date, note, swap_request_id)
            end

          after? ->
            update_assignment!(assignment, %{effective_from: Date.add(date, 1)})

            if new_shift_id do
              insert_segment!(employee_id, new_shift_id, date, date, note, swap_request_id)
            end

          true ->
            if new_shift_id do
              update_assignment!(assignment, %{
                shift_id: new_shift_id,
                note: note,
                swap_request_id: swap_request_id
              })
            else
              Repo.delete!(assignment)
            end
        end
    end

    :ok
  end

  defp insert_segment!(employee_id, shift_id, from, until, note, swap_request_id) do
    %ShiftAssignment{
      employee_id: employee_id,
      shift_id: shift_id,
      effective_from: from,
      effective_until: until,
      note: note,
      swap_request_id: swap_request_id
    }
    |> ShiftAssignment.changeset(%{})
    |> Repo.insert!()
  end

  defp update_assignment!(assignment, attrs) do
    assignment
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp earliest_result_start(request) do
    request = Repo.preload(request, [:requester_shift, :counterpart_shift])

    starts =
      case request.kind do
        "shift" ->
          [
            shift_start_utc(request.counterpart_shift, request.requester_date),
            shift_start_utc(request.requester_shift, request.counterpart_date)
          ]

        "hari" ->
          [
            shift_start_utc(request.requester_shift, request.requester_date),
            shift_start_utc(request.counterpart_shift, request.counterpart_date)
          ]
      end

    Enum.min(starts, DateTime)
  end

  defp attendance_exists?(request) do
    dates = Enum.uniq([request.requester_date, request.counterpart_date])
    employee_ids = [request.requester_id, request.counterpart_id]

    Repo.exists?(
      from a in AttendanceRecord,
        where: a.employee_id in ^employee_ids and a.attendance_date in ^dates
    )
  end

  ## Slot, riwayat, kunci

  defp slot_pairs(request) do
    dates = Enum.uniq([request.requester_date, request.counterpart_date])

    for employee_id <- [request.requester_id, request.counterpart_id],
        date <- dates,
        do: {employee_id, date}
  end

  defp claim_slot_pairs(request) do
    # Slot pengaju pada requester_date sudah ada sejak tawaran.
    slot_pairs(request) -- [{request.requester_id, request.requester_date}]
  end

  defp insert_slots(request, pairs) do
    Enum.reduce_while(pairs, :ok, fn {employee_id, date}, :ok ->
      case %Slot{}
           |> Slot.changeset(%{
             request_id: request.id,
             employee_id: employee_id,
             date: date,
             active: true
           })
           |> Repo.insert() do
        {:ok, _slot} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, {:validation, changeset_messages(changeset)}}}
      end
    end)
  end

  defp deactivate_slots(request) do
    now = Attendance.utc_now()

    Repo.update_all(
      from(s in Slot, where: s.request_id == ^request.id and s.active == true),
      set: [active: false, updated_at: now]
    )

    :ok
  end

  defp insert_history!(request, user, employee, actor_kind, action, from, to, reason, detail) do
    %History{}
    |> History.changeset(%{
      request_id: request.id,
      actor_user_id: user && user.id,
      actor_employee_id: employee && employee.id,
      actor_kind: actor_kind,
      action: action,
      from_status: from,
      to_status: to,
      reason: reason,
      detail: detail
    })
    |> Repo.insert!()
  end

  defp lock_request(id) do
    Repo.one(from r in Request, where: r.id == ^id, lock: "FOR UPDATE")
  end

  defp lock_employees(employee_ids) do
    Repo.all(
      from e in Employee,
        where: e.id in ^employee_ids,
        order_by: [asc: e.id],
        lock: "FOR UPDATE",
        select: e.id
    )
  end

  defp insert_request(attrs) do
    %Request{} |> Request.changeset(attrs) |> Repo.insert()
  end

  defp update_request(request, attrs) do
    request |> Request.changeset(attrs) |> Repo.update()
  end

  # Transaksi bisnis + notifikasi satu kesatuan (pola FR-10);
  # constraint database (slot unik) jadi pesan, bukan 500.
  defp transact(fun) do
    Notifications.transact(fun)
  rescue
    e in Ecto.ConstraintError ->
      {:error, {:validation, ["bentrok data tukar shift: " <> Exception.message(e)]}}
  end

  defp unwrap_expired({:ok, {:expired, _request}}), do: {:error, :expired}
  defp unwrap_expired(other), do: other

  ## Notifikasi kategori tukar_shift (§9, tanpa alasan)

  defp notify_pending_approvers(request, actor_user_id) do
    request =
      Repo.preload(request, [:requester, :counterpart, :requester_shift, :counterpart_shift])

    body =
      "Pengajuan tukar shift menunggu penilaian Anda: #{summary_text(request)}." <>
        if(request.warnings != [], do: " Ada peringatan yang perlu dikonfirmasi.", else: "")

    Enum.each(Request.approver_slots(request), fn slot ->
      cond do
        slot.decision ->
          :ok

        slot.employee_id ->
          notify_employee_party(
            request,
            slot.employee_id,
            "shift_swap_pending_approval",
            "Tukar shift menunggu penilaian",
            body,
            actor_user_id,
            "pending_approval",
            "/atasan/tukar-shift"
          )

        slot.is_hr ->
          notify_hr_queue(request, body, actor_user_id)
      end
    end)
  end

  defp notify_hr_queue(request, body, actor_user_id) do
    ids =
      "shift_swaps.manage"
      |> Authorization.users_with_permission()
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 == actor_user_id))

    notify_users(
      request,
      ids,
      "shift_swap_pending_approval",
      "Tukar shift menunggu penilaian HR",
      body,
      "pending_approval",
      "/hr/tukar-shift"
    )
  end

  defp notify_parties(request, event, title, body, actor_user_id, suffix) do
    [request.requester_id, request.counterpart_id]
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(0, fn employee_id, acc ->
      acc +
        notify_employee_party(
          request,
          employee_id,
          event,
          title,
          body,
          actor_user_id,
          suffix,
          "/tukar-shift"
        )
    end)
  end

  defp notify_approver_employees(request, event, title, body, actor_user_id, suffix) do
    request
    |> Request.approver_slots()
    |> Enum.map(& &1.employee_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(0, fn employee_id, acc ->
      acc +
        notify_employee_party(
          request,
          employee_id,
          event,
          title,
          body,
          actor_user_id,
          suffix,
          "/atasan/tukar-shift"
        )
    end)
  end

  defp notify_hr(request, event, title, body, actor_user_id, suffix) do
    party_user_ids =
      [request.requester_id, request.counterpart_id]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Notifications.active_user_id_for_employee/1)

    ids =
      (Authorization.users_with_permission("shift_swaps.view") ++
         Authorization.users_with_permission("shift_swaps.manage"))
      |> Enum.map(& &1.id)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == actor_user_id or &1 in party_user_ids))

    notify_users(request, ids, event, title, body, suffix, "/hr/tukar-shift")
  end

  defp notify_employee_party(
         request,
         employee_id,
         event,
         title,
         body,
         actor_user_id,
         suffix,
         path
       ) do
    {:ok, result} =
      Notifications.notify_employee(
        employee_id,
        notification_attrs(request, event, title, body, suffix, path),
        exclude_user_ids: Enum.reject([actor_user_id], &is_nil/1)
      )

    result.created
  end

  defp notify_users(request, user_ids, event, title, body, suffix, path) do
    {:ok, result} =
      Notifications.notify(
        user_ids,
        notification_attrs(request, event, title, body, suffix, path)
      )

    result.created
  end

  defp notification_attrs(request, event, title, body, suffix, path) do
    %{
      event_type: event,
      category: "tukar_shift",
      title: title,
      body: body,
      email_body:
        "Ada pembaruan tukar shift di HRIS. Buka menu Tukar Shift untuk melihat rinciannya. Alasan tukar tidak dikirim lewat email.",
      path: path,
      entity_type: "shift_swap_request",
      entity_id: request.id,
      dedupe_key: "#{event}:#{request.id}:#{suffix}"
    }
  end

  ## Ringkasan & pesan

  @doc "Ringkasan satu baris pengajuan (tanpa alasan) untuk layar/notifikasi."
  def summary_text(request) do
    request =
      Repo.preload(request, [:requester, :counterpart, :requester_shift, :counterpart_shift])

    requester_name = request.requester && request.requester.name
    counterpart_name = request.counterpart && request.counterpart.name
    requester_shift = request.requester_shift && request.requester_shift.name
    counterpart_shift = request.counterpart_shift && request.counterpart_shift.name

    case request.kind do
      "shift" ->
        "#{requester_name} (#{requester_shift}) ↔ #{counterpart_name} (#{counterpart_shift}) pada #{format_date(request.requester_date)}"

      "hari" ->
        "#{counterpart_name} menggantikan #{requester_name} (#{requester_shift}) #{format_date(request.requester_date)}; #{requester_name} menggantikan #{counterpart_name} (#{counterpart_shift}) #{format_date(request.counterpart_date)}"

      _ ->
        "#{requester_name} menawarkan shift #{requester_shift} pada #{format_date(request.requester_date)}"
    end
  end

  def format_date(nil), do: "-"
  def format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  def warning_text(warnings) do
    warnings |> Enum.map(& &1["message"]) |> Enum.join(" ")
  end

  defp warning(code, message), do: %{"code" => code, "message" => message}

  @doc "Pesan Bahasa Indonesia untuk hasil error konteks."
  def error_message({:validation, messages}), do: Enum.join(messages, " ")
  def error_message(:no_employee), do: "Akun Anda belum terhubung ke data karyawan. Hubungi HR."
  def error_message(:not_found), do: "Pengajuan tukar shift tidak ditemukan."
  def error_message(:unauthorized), do: "Anda tidak berhak atas pengajuan tukar shift ini."
  def error_message(:already_decided), do: "Pengajuan ini sudah diputuskan/dibatalkan."
  def error_message(:invalid_decision), do: "Keputusan tidak dikenal."
  def error_message(:invalid_kind), do: "Bentuk tukar tidak dikenal."
  def error_message(:kind_not_accepted), do: "Bentuk tukar itu tidak diterima tawaran ini."
  def error_message(:self_swap), do: "Tidak bisa mengklaim tawaran sendiri."
  def error_message(:offer_taken), do: "Tawaran sudah diambil karyawan lain."

  def error_message(:expired),
    do: "Pengajuan kedaluwarsa (batas waktu/jadwal berubah). Ajukan ulang bila masih perlu."

  def error_message(:reason_required), do: "Alasan wajib diisi."
  def error_message(:reason_too_long), do: "Alasan terlalu panjang."

  def error_message(:warnings_not_confirmed),
    do: "Peringatan harus dikonfirmasi eksplisit sebelum menyetujui."

  def error_message(:already_started),
    do:
      "Shift hasil tukar sudah mulai; pembatalan tidak bisa, koreksi kehadiran lewat koreksi absensi."

  def error_message(:attendance_exists),
    do: "Sudah ada absensi pada tanggal tukar; pembatalan tidak bisa."

  def error_message(:schedule_changed_cancel),
    do:
      "Jadwal hasil tukar sudah berubah sesudah persetujuan; batalkan/ubah manual lewat penugasan HR."

  def error_message(:invalid_date), do: "Tanggal tidak valid."
  def error_message(:invalid_id), do: "Pilihan tidak valid."
  def error_message(other), do: "Gagal: #{inspect(other)}"

  ## Parsing & util

  defp attr(attrs, key) when is_map(attrs) do
    Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))
  end

  defp attr(_attrs, _key), do: nil

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {parsed, ""} when parsed > 0 -> {:ok, parsed}
      _ -> {:error, :invalid_id}
    end
  end

  defp parse_id(_id), do: {:error, :invalid_id}

  defp parse_date(%Date{} = date), do: {:ok, date}

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  defp parse_date(_value), do: {:error, :invalid_date}

  defp parse_kind(kind) when kind in ["shift", "hari"], do: {:ok, kind}
  defp parse_kind(_kind), do: {:error, :invalid_kind}

  defp counterpart_date_for("shift", requester_date, _value), do: {:ok, requester_date}
  defp counterpart_date_for("hari", _requester_date, value), do: parse_date(value)

  defp parse_accepted_kinds(kinds) when is_list(kinds) do
    kinds = kinds |> Enum.filter(&(&1 in ["shift", "hari"])) |> Enum.uniq()
    if kinds == [], do: {:error, :invalid_kind}, else: {:ok, kinds}
  end

  defp parse_accepted_kinds(kind) when kind in ["shift", "hari"], do: {:ok, [kind]}
  defp parse_accepted_kinds(_kinds), do: {:error, :invalid_kind}

  defp parse_reason(nil, _max), do: {:ok, nil}

  defp parse_reason(reason, max) when is_binary(reason) do
    case String.trim(reason) do
      "" -> {:ok, nil}
      trimmed when byte_size(trimmed) <= max -> {:ok, trimmed}
      _ -> {:error, :reason_too_long}
    end
  end

  defp parse_reason(_reason, _max), do: {:error, :reason_too_long}

  defp reload_employee(%Employee{id: id}) do
    Employee
    |> where([e], e.id == ^id)
    |> preload([:department, :position, :supervisor, :user])
    |> Repo.one!()
  end

  defp active_account?(%Employee{user: %User{status: "aktif"}}), do: true
  defp active_account?(%Employee{}), do: false

  defp position_name(%Employee{position: %{name: name}}), do: name
  defp position_name(_employee), do: "tanpa jabatan"

  defp shift_window_jakarta(%Shift{} = shift, %Date{} = date) do
    start = NaiveDateTime.new!(date, shift.start_time)
    end_date = if Shift.crosses_midnight?(shift), do: Date.add(date, 1), else: date
    finish = NaiveDateTime.new!(end_date, shift.end_time)
    {start, finish}
  end

  defp shift_start_utc(%Shift{} = shift, %Date{} = date) do
    {start, _finish} = shift_window_jakarta(shift, date)
    Attendance.jakarta_to_utc(start)
  end

  defp changeset_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.flat_map(fn {_field, messages} -> messages end)
  end
end
