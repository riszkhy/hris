defmodule Hris.Bpjs do
  @moduledoc """
  Rekap BPJS untuk pembayaran (FR-23 Sprint 23 §5).

  Rekap dibaca dari rincian `bpjs_*` slip run payroll — TIDAK
  menghitung ulang tarif, jadi rekap selalu sama dengan slip.
  Run terbit = rekap siap bayar; run draf/menunggu/disetujui hanya
  pratinjau berlabel "belum terbit" dan tidak bisa ditandai
  terbayar. Status terbayar dicatat manual per lembaga
  (Kesehatan vs Ketenagakerjaan) di `bpjs_recaps` + audit
  `bpjs_recap_history`; angka tidak disalin, hanya snapshot total
  saat ditandai terbayar.

  Pemeriksaan selisih (§5.1): rincian per program dibandingkan
  dengan `bpjs_employee_total`/`bpjs_employer_total` slip dan
  snapshot total persetujuan run. Koreksi total BPJS manual
  (Sprint 22) yang tidak mengubah rincian terdeteksi per karyawan
  sebagai peringatan merah dan MEMBLOKIR penandaan terbayar
  sampai dibereskan HR — rekap memakai rincian per program.

  Izin (tanpa permission baru, tetap 43): lihat `payroll.view`
  atau `payroll.manage`, tandai/batal terbayar + unggah bukti
  `payroll.manage`, ekspor laporan `bpjs` di `Hris.Reports`
  (`reports.export_payroll`). Nomor kepesertaan BPJS tidak
  disimpan dan tidak diekspor (OI-77).

  Pengingat H+3/H+7 sesudah payday ke `payroll.manage` adalah
  pengingat relatif terhadap tanggal gajian, BUKAN klaim tenggat
  hukum setor BPJS (tenggat perusahaan belum dikonfirmasi HR).
  Rekap periode lama bisa ditandai terbayar retroaktif dengan
  tanggal sebenarnya; pembayaran yang sudah terjadi sebelum
  dicatat berlabel "dicatat susulan".
  """

  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Bpjs.{Recap, RecapHistory}
  alias Hris.Documents
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Payroll.{Payslip, Run}
  alias Hris.Repo

  @institutions Recap.institutions()

  def institutions, do: @institutions
  def institution_label(institution), do: Recap.institution_label(institution)

  def can_view?(user),
    do: Authorization.can?(user, "payroll.view") or Authorization.can?(user, "payroll.manage")

  def can_manage?(user), do: Authorization.can?(user, "payroll.manage")

  ## Rekap per run

  @doc """
  Rekap BPJS satu run dari rincian slipnya (tidak hitung ulang).

  Mengembalikan map: `:run`, `:published?`, `:preview?`, `:rows`
  (per karyawan per program porsi karyawan/perusahaan + selisih
  rincian vs total slip), `:summary` per lembaga
  (`%{"kesehatan" => %{participants, employee_total,
  employer_total, total}, ...}`), `:totals` (rincian karyawan/
  perusahaan = beban perusahaan, total setor, total slip),
  `:discrepancies` (per karyawan), `:approval` (snapshot
  persetujuan + selisihnya vs rincian, `nil` untuk run lama
  tanpa snapshot), `:has_discrepancy?`, `:can_mark_paid?`, dan
  `:recaps` status terbayar per lembaga (`%Recap{}` atau `nil`
  bila belum pernah ditandai).
  """
  def recap(%Run{} = run) do
    payslips =
      Repo.all(
        from p in Payslip,
          where: p.payroll_run_id == ^run.id,
          join: e in assoc(p, :employee),
          order_by: [asc: e.name, asc: e.employee_code],
          preload: [employee: []]
      )

    rows = Enum.map(payslips, &row/1)
    summary = summary(rows)
    totals = totals(rows)
    discrepancies = Enum.filter(rows, & &1.discrepancy?)
    approval = approval_check(run, totals)
    has_discrepancy? = discrepancies != [] or (approval != nil and approval.discrepancy?)
    published? = run.status == "published"

    %{
      run: run,
      published?: published?,
      preview?: not published?,
      rows: rows,
      summary: summary,
      totals: totals,
      discrepancies: discrepancies,
      approval: approval,
      has_discrepancy?: has_discrepancy?,
      can_mark_paid?: published? and not has_discrepancy?,
      recaps: recaps_by_institution(run.id)
    }
  end

  defp row(%Payslip{} = slip) do
    programs = %{
      kesehatan: program(slip.bpjs_kesehatan_employee, slip.bpjs_kesehatan_employer),
      jht: program(slip.bpjs_jht_employee, slip.bpjs_jht_employer),
      jp: program(slip.bpjs_jp_employee, slip.bpjs_jp_employer),
      jkk: program(0, slip.bpjs_jkk_employer),
      jkm: program(0, slip.bpjs_jkm_employer)
    }

    employee_detail =
      slip.bpjs_kesehatan_employee + slip.bpjs_jht_employee + slip.bpjs_jp_employee

    employer_detail =
      slip.bpjs_kesehatan_employer + slip.bpjs_jht_employer + slip.bpjs_jp_employer +
        slip.bpjs_jkk_employer + slip.bpjs_jkm_employer

    diff_employee = slip.bpjs_employee_total - employee_detail
    diff_employer = slip.bpjs_employer_total - employer_detail

    %{
      payslip: slip,
      employee: slip.employee,
      employee_status: slip.employee_status,
      wage_base: slip.bpjs_wage_base,
      programs: programs,
      kesehatan_total: programs.kesehatan.total,
      ketenagakerjaan_employee: slip.bpjs_jht_employee + slip.bpjs_jp_employee,
      ketenagakerjaan_employer:
        slip.bpjs_jht_employer + slip.bpjs_jp_employer + slip.bpjs_jkk_employer +
          slip.bpjs_jkm_employer,
      employee_total: employee_detail,
      employer_total: employer_detail,
      total: employee_detail + employer_detail,
      slip_employee_total: slip.bpjs_employee_total,
      slip_employer_total: slip.bpjs_employer_total,
      diff_employee: diff_employee,
      diff_employer: diff_employer,
      discrepancy?: diff_employee != 0 or diff_employer != 0,
      note: row_note(slip, employee_detail + employer_detail)
    }
  end

  defp program(employee, employer),
    do: %{employee: employee, employer: employer, total: employee + employer}

  # Karyawan BPJS nol / sebagian tampil apa adanya + alasannya
  # (peringatan slip), tidak disembunyikan (§5.1).
  defp row_note(slip, total) do
    bpjs_warnings = Enum.filter(slip.warnings || [], &String.contains?(&1, "BPJS"))

    cond do
      bpjs_warnings != [] ->
        Enum.join(bpjs_warnings, "; ")

      total == 0 ->
        "BPJS nol pada slip ini — periksa peringatan slip."

      slip.employee_status == "harian" and slip.bpjs_kesehatan_employee == 0 and
        slip.bpjs_jht_employee == 0 and slip.bpjs_jp_employee == 0 ->
        "Harian: JKK + JKM porsi perusahaan saja (belum peserta penuh)."

      true ->
        nil
    end
  end

  defp summary(rows) do
    kesehatan = %{
      participants: Enum.count(rows, &(&1.kesehatan_total > 0)),
      employee_total: sum(rows, & &1.programs.kesehatan.employee),
      employer_total: sum(rows, & &1.programs.kesehatan.employer)
    }

    ketenagakerjaan = %{
      participants:
        Enum.count(rows, &(&1.ketenagakerjaan_employee + &1.ketenagakerjaan_employer > 0)),
      employee_total: sum(rows, & &1.ketenagakerjaan_employee),
      employer_total: sum(rows, & &1.ketenagakerjaan_employer)
    }

    %{
      "kesehatan" =>
        Map.put(kesehatan, :total, kesehatan.employee_total + kesehatan.employer_total),
      "ketenagakerjaan" =>
        Map.put(
          ketenagakerjaan,
          :total,
          ketenagakerjaan.employee_total + ketenagakerjaan.employer_total
        )
    }
  end

  defp totals(rows) do
    employee_detail = sum(rows, & &1.employee_total)
    employer_detail = sum(rows, & &1.employer_total)

    %{
      employee_total: employee_detail,
      # Beban perusahaan di luar gaji (§5.1).
      employer_total: employer_detail,
      total: employee_detail + employer_detail,
      slip_employee_total: sum(rows, & &1.slip_employee_total),
      slip_employer_total: sum(rows, & &1.slip_employer_total),
      payslip_count: length(rows)
    }
  end

  defp sum(rows, fun), do: rows |> Enum.map(fun) |> Enum.sum()

  # Snapshot total persetujuan (Sprint 22) vs rincian rekap.
  # Run lama tanpa snapshot: nil, bukan selisih karangan.
  defp approval_check(%Run{approval_totals: nil}, _totals), do: nil
  defp approval_check(%Run{approval_totals: totals}, _totals) when totals == %{}, do: nil

  defp approval_check(%Run{approval_totals: approval}, totals) do
    employee = approval["bpjs_employee"]
    employer = approval["bpjs_employer"]

    if is_integer(employee) and is_integer(employer) do
      diff_employee = employee - totals.employee_total
      diff_employer = employer - totals.employer_total

      %{
        bpjs_employee: employee,
        bpjs_employer: employer,
        diff_employee: diff_employee,
        diff_employer: diff_employer,
        discrepancy?: diff_employee != 0 or diff_employer != 0
      }
    end
  end

  @doc "Status terbayar per lembaga satu run: `%{institution => %Recap{} | nil}`."
  def recaps_by_institution(run_id) do
    stored =
      Repo.all(
        from r in Recap,
          where: r.payroll_run_id == ^run_id,
          preload: [:paid_by]
      )
      |> Map.new(&{&1.institution, &1})

    Map.new(@institutions, &{&1, Map.get(stored, &1)})
  end

  def get_recap(id) do
    case parse_id(id) do
      nil -> nil
      id -> Recap |> Repo.get(id) |> preload_recap()
    end
  end

  defp preload_recap(nil), do: nil
  defp preload_recap(%Recap{} = recap), do: Repo.preload(recap, [:paid_by, :payroll_run])

  @doc "Riwayat audit satu rekap, kronologis (pelaku ter-preload)."
  def list_history(%Recap{id: id}) do
    Repo.all(
      from h in RecapHistory,
        where: h.bpjs_recap_id == ^id,
        order_by: [asc: h.inserted_at, asc: h.id],
        preload: [:actor]
    )
  end

  def list_history(_recap), do: []

  @doc "Riwayat audit semua lembaga satu run, kronologis."
  def list_run_history(%Run{id: run_id}) do
    Repo.all(
      from h in RecapHistory,
        join: r in Recap,
        on: r.id == h.bpjs_recap_id,
        where: r.payroll_run_id == ^run_id,
        order_by: [asc: h.inserted_at, asc: h.id],
        preload: [:actor, bpjs_recap: []]
    )
  end

  ## Tandai terbayar / batal

  @doc """
  Tandai satu lembaga terbayar (manual, `payroll.manage`).

  `attrs`: `"paid_on"` (wajib, tidak boleh masa depan), `"note"`
  opsional (nomor billing/VA teks bebas), `"recorded_late"`
  opsional — bawaan: pembayaran sebelum hari pencatatan berarti
  dicatat susulan. `file` bukti opsional
  `%{binary, content_type, filename}` (jpg/png/webp/PDF maks
  10 MB, storage privat pola dokumen; produksi tanpa S3 diblokir).

  Ditolak: run belum terbit (`:not_published`, pratinjau tidak
  bisa ditandai), selisih rincian/snapshot belum beres
  (`:discrepancy`), sudah terbayar (`:already_paid`), tanpa izin
  (`:unauthorized`). Snapshot total lembaga + rekap disimpan.
  """
  def mark_paid(run, institution, attrs, user, file \\ nil, opts \\ [])

  def mark_paid(%Run{} = run, institution, attrs, user, file, opts)
      when institution in @institutions do
    today = Keyword.get(opts, :today, Attendance.jakarta_today())
    recap_data = recap(run)
    existing = recap_data.recaps[institution]

    with :ok <- ensure_manage(user),
         :ok <- ensure_published(run),
         :ok <- ensure_no_discrepancy(recap_data),
         :ok <- ensure_not_paid(existing),
         {:ok, paid_on} <- parse_paid_on(attrs, today),
         {:ok, validated} <- validate_optional_file(file) do
      note = blank_to_nil(attrs["note"] || attrs[:note])

      recorded_late =
        case attrs["recorded_late"] || attrs[:recorded_late] do
          value when value in [true, "true", "1"] -> true
          value when value in [false, "false", "0"] -> false
          _other -> Date.compare(paid_on, today) == :lt
        end

      snapshot = totals_snapshot(recap_data, institution)

      store_proof(validated, run, institution, fn proof ->
        Repo.transaction(fn ->
          recap =
            upsert_recap!(existing, %{
              payroll_run_id: run.id,
              institution: institution,
              status: "terbayar",
              paid_on: paid_on,
              paid_by_id: user.id,
              note: note,
              recorded_late: recorded_late,
              proof_storage_key: proof && proof.storage_key,
              proof_filename: proof && proof.filename,
              proof_content_type: proof && proof.content_type,
              proof_byte_size: proof && proof.byte_size,
              totals_snapshot: snapshot
            })

          insert_history!(recap, "terbayar", user, nil, %{
            "paid_on" => Date.to_iso8601(paid_on),
            "note" => note,
            "recorded_late" => recorded_late,
            "proof_filename" => proof && proof.filename,
            "totals_snapshot" => snapshot
          })

          preload_recap(recap)
        end)
      end)
    end
  end

  def mark_paid(%Run{}, _institution, _attrs, _user, _file, _opts),
    do: {:error, :invalid_institution}

  @doc """
  Batalkan tanda terbayar beralasan wajib (`payroll.manage`):
  status kembali belum dibayar, tanggal/pelaku/catatan/bukti
  dibersihkan dari rekap (riwayat audit menyimpan konteksnya),
  objek bukti dihapus dari storage sesudah transaksi.
  """
  def cancel_paid(%Recap{} = recap, reason, user) do
    reason = if is_binary(reason), do: String.trim(reason), else: ""

    with :ok <- ensure_manage(user),
         :ok <- ensure_paid(recap),
         :ok <- ensure_reason(reason) do
      old_proof_key = recap.proof_storage_key

      result =
        Repo.transaction(fn ->
          updated =
            recap
            |> Recap.changeset(%{
              status: "belum_dibayar",
              paid_on: nil,
              paid_by_id: nil,
              note: nil,
              recorded_late: false,
              proof_storage_key: nil,
              proof_filename: nil,
              proof_content_type: nil,
              proof_byte_size: nil,
              totals_snapshot: %{}
            })
            |> Repo.update!()

          insert_history!(updated, "batal_terbayar", user, reason, %{
            "paid_on" => recap.paid_on && Date.to_iso8601(recap.paid_on),
            "note" => recap.note,
            "recorded_late" => recap.recorded_late,
            "proof_filename" => recap.proof_filename,
            "totals_snapshot" => recap.totals_snapshot
          })

          preload_recap(updated)
        end)

      case result do
        {:ok, updated} ->
          delete_proof_object(old_proof_key, recap.id)
          {:ok, updated}

        {:error, _} = error ->
          error
      end
    end
  end

  @doc """
  Unggah/ganti bukti bayar sesudah ditandai terbayar
  (`payroll.manage`); berkas lama dihapus sesudah transaksi,
  riwayat mencatat nama berkas baru.
  """
  def attach_proof(%Recap{} = recap, user, file) do
    run = Repo.get!(Run, recap.payroll_run_id)

    with :ok <- ensure_manage(user),
         :ok <- ensure_paid(recap),
         {:ok, validated} <- validate_required_file(file) do
      old_proof_key = recap.proof_storage_key

      result =
        store_proof(validated, run, recap.institution, fn proof ->
          Repo.transaction(fn ->
            updated =
              recap
              |> Recap.changeset(%{
                proof_storage_key: proof.storage_key,
                proof_filename: proof.filename,
                proof_content_type: proof.content_type,
                proof_byte_size: proof.byte_size
              })
              |> Repo.update!()

            insert_history!(updated, "bukti_diunggah", user, nil, %{
              "proof_filename" => proof.filename
            })

            preload_recap(updated)
          end)
        end)

      case result do
        {:ok, updated} ->
          if old_proof_key && old_proof_key != updated.proof_storage_key do
            delete_proof_object(old_proof_key, recap.id)
          end

          {:ok, updated}

        {:error, _} = error ->
          error
      end
    end
  end

  @doc "True bila user boleh melihat/mengunduh bukti (`payroll.view`/`payroll.manage`)."
  def can_view_proof?(user, %Recap{proof_storage_key: key}) when is_binary(key),
    do: can_view?(user)

  def can_view_proof?(_user, _recap), do: false

  @doc """
  Catat audit akses bukti sebelum byte dikirim controller.
  `action`: `"bukti_dilihat" | "bukti_diunduh"`.
  """
  def record_proof_access(user, %Recap{} = recap, action)
      when action in ["bukti_dilihat", "bukti_diunduh"] do
    %RecapHistory{}
    |> RecapHistory.changeset(%{
      bpjs_recap_id: recap.id,
      action: action,
      actor_id: user && user.id,
      detail: %{"proof_filename" => recap.proof_filename}
    })
    |> Repo.insert()
  end

  defp upsert_recap!(nil, attrs) do
    %Recap{} |> Recap.changeset(attrs) |> Repo.insert!()
  end

  defp upsert_recap!(%Recap{} = existing, attrs) do
    existing |> Recap.changeset(attrs) |> Repo.update!()
  end

  defp insert_history!(recap, action, user, reason, detail) do
    %RecapHistory{}
    |> RecapHistory.changeset(%{
      bpjs_recap_id: recap.id,
      action: action,
      reason: reason,
      detail: detail,
      actor_id: user && user.id
    })
    |> Repo.insert!()
  end

  defp totals_snapshot(recap_data, institution) do
    summary = recap_data.summary[institution]
    totals = recap_data.totals

    %{
      "institution" => institution,
      "participants" => summary.participants,
      "employee_total" => summary.employee_total,
      "employer_total" => summary.employer_total,
      "total" => summary.total,
      "recap_employee_total" => totals.employee_total,
      "recap_employer_total" => totals.employer_total,
      "recap_total" => totals.total,
      "slip_employee_total" => totals.slip_employee_total,
      "slip_employer_total" => totals.slip_employer_total,
      "payslip_count" => totals.payslip_count
    }
  end

  defp ensure_manage(user) do
    if can_manage?(user), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_published(%Run{status: "published"}), do: :ok
  defp ensure_published(%Run{}), do: {:error, :not_published}

  defp ensure_no_discrepancy(%{has_discrepancy?: false}), do: :ok
  defp ensure_no_discrepancy(_recap_data), do: {:error, :discrepancy}

  defp ensure_not_paid(%Recap{status: "terbayar"}), do: {:error, :already_paid}
  defp ensure_not_paid(_existing), do: :ok

  defp ensure_paid(%Recap{status: "terbayar"}), do: :ok
  defp ensure_paid(_recap), do: {:error, :not_paid}

  defp ensure_reason(""), do: {:error, :reason_required}
  defp ensure_reason(_reason), do: :ok

  defp parse_paid_on(attrs, today) do
    value = attrs["paid_on"] || attrs[:paid_on]

    parsed =
      cond do
        match?(%Date{}, value) -> {:ok, value}
        is_binary(value) and String.trim(value) != "" -> Date.from_iso8601(String.trim(value))
        true -> :error
      end

    case parsed do
      {:ok, %Date{} = paid_on} ->
        if Date.compare(paid_on, today) == :gt do
          {:error, :paid_on_in_future}
        else
          {:ok, paid_on}
        end

      _other ->
        {:error, :paid_on_required}
    end
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp validate_optional_file(nil), do: {:ok, nil}

  defp validate_optional_file(file) do
    with :ok <- ensure_storage_ready() do
      Documents.validate_file(file)
    end
  end

  defp validate_required_file(file) do
    with :ok <- ensure_storage_ready() do
      Documents.validate_file(file)
    end
  end

  defp ensure_storage_ready do
    if Documents.storage_blocked?(), do: {:error, :storage_not_configured}, else: :ok
  end

  # Simpan bukti dulu, metadata menyusul; metadata gagal = berkas
  # yatim dibersihkan (pola dokumen karyawan).
  defp store_proof(nil, _run, _institution, fun), do: fun.(nil)

  defp store_proof(validated, run, institution, fun) do
    storage_key = proof_key(run.id, institution, validated.content_type)

    case Storage.put(storage_key, validated.binary, validated.content_type) do
      :ok ->
        proof = %{
          storage_key: storage_key,
          filename: validated.filename,
          content_type: validated.content_type,
          byte_size: byte_size(validated.binary)
        }

        try do
          case fun.(proof) do
            {:ok, _} = ok ->
              ok

            {:error, _} = error ->
              Storage.delete(storage_key)
              error
          end
        rescue
          error ->
            Storage.delete(storage_key)
            reraise error, __STACKTRACE__
        end

      {:error, reason} ->
        {:error, {:storage_failed, reason}}
    end
  end

  defp proof_key(run_id, institution, content_type) do
    ext =
      case content_type do
        "image/jpeg" -> "jpg"
        "image/png" -> "png"
        "image/webp" -> "webp"
        "application/pdf" -> "pdf"
        _other -> "bin"
      end

    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    "bpjs-proofs/#{run_id}/#{institution}/#{unique}.#{ext}"
  end

  defp delete_proof_object(nil, _recap_id), do: :ok

  defp delete_proof_object(storage_key, recap_id) do
    case Storage.delete(storage_key) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Objek bukti BPJS gagal dihapus dari storage (recap_id=#{recap_id}): " <>
            "#{inspect(reason)}. Status rekap tetap berlaku; berkas yatim " <>
            "dibersihkan operasional."
        )
    end
  end

  ## Panel dashboard + pengingat

  @doc """
  Rekap run terbit yang belum dibayar per lembaga + umur sejak
  payday (hari), terlama dulu. Total per lembaga dihitung agregat
  dari rincian slip (sumber yang sama dengan rekap).
  """
  def unpaid(today \\ Attendance.jakarta_today()) do
    runs =
      Repo.all(
        from r in Run,
          where: r.status == "published",
          order_by: [asc: r.payday_date, asc: r.id]
      )

    totals_by_run = institution_totals_by_run(Enum.map(runs, & &1.id))

    recaps_by_run =
      Repo.all(from r in Recap, where: r.payroll_run_id in ^Enum.map(runs, & &1.id))
      |> Enum.group_by(& &1.payroll_run_id, & &1)

    Enum.flat_map(runs, fn run ->
      stored = Map.new(Map.get(recaps_by_run, run.id, []), &{&1.institution, &1})
      totals = Map.get(totals_by_run, run.id, %{})

      Enum.flat_map(@institutions, fn institution ->
        recap = Map.get(stored, institution)

        if recap && recap.status == "terbayar" do
          []
        else
          summary =
            Map.get(totals, institution, %{
              participants: 0,
              employee_total: 0,
              employer_total: 0,
              total: 0
            })

          [
            %{
              run: run,
              institution: institution,
              institution_label: institution_label(institution),
              age_days: Date.diff(today, run.payday_date),
              participants: summary.participants,
              employee_total: summary.employee_total,
              employer_total: summary.employer_total,
              total: summary.total,
              recap: recap
            }
          ]
        end
      end)
    end)
  end

  @doc "Data panel dashboard rekap BPJS belum dibayar."
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    entries = unpaid(today)

    %{
      entries: entries,
      count: length(entries),
      kesehatan_count: Enum.count(entries, &(&1.institution == "kesehatan")),
      ketenagakerjaan_count: Enum.count(entries, &(&1.institution == "ketenagakerjaan")),
      oldest_age_days: entries |> Enum.map(& &1.age_days) |> Enum.max(fn -> nil end)
    }
  end

  # Agregat per run per lembaga dari rincian slip (satu query).
  defp institution_totals_by_run([]), do: %{}

  defp institution_totals_by_run(run_ids) do
    rows =
      Repo.all(
        from p in Payslip,
          where: p.payroll_run_id in ^run_ids,
          group_by: p.payroll_run_id,
          select: %{
            run_id: p.payroll_run_id,
            kesehatan_participants:
              type(
                sum(
                  fragment(
                    "CASE WHEN ? + ? > 0 THEN 1 ELSE 0 END",
                    p.bpjs_kesehatan_employee,
                    p.bpjs_kesehatan_employer
                  )
                ),
                :integer
              ),
            kesehatan_employee: type(sum(p.bpjs_kesehatan_employee), :integer),
            kesehatan_employer: type(sum(p.bpjs_kesehatan_employer), :integer),
            tk_participants:
              type(
                sum(
                  fragment(
                    "CASE WHEN ? + ? + ? + ? + ? + ? > 0 THEN 1 ELSE 0 END",
                    p.bpjs_jht_employee,
                    p.bpjs_jp_employee,
                    p.bpjs_jht_employer,
                    p.bpjs_jp_employer,
                    p.bpjs_jkk_employer,
                    p.bpjs_jkm_employer
                  )
                ),
                :integer
              ),
            tk_employee: type(sum(p.bpjs_jht_employee + p.bpjs_jp_employee), :integer),
            tk_employer:
              type(
                sum(
                  p.bpjs_jht_employer + p.bpjs_jp_employer + p.bpjs_jkk_employer +
                    p.bpjs_jkm_employer
                ),
                :integer
              )
          }
      )

    Map.new(rows, fn row ->
      {row.run_id,
       %{
         "kesehatan" => %{
           participants: row.kesehatan_participants || 0,
           employee_total: row.kesehatan_employee || 0,
           employer_total: row.kesehatan_employer || 0,
           total: (row.kesehatan_employee || 0) + (row.kesehatan_employer || 0)
         },
         "ketenagakerjaan" => %{
           participants: row.tk_participants || 0,
           employee_total: row.tk_employee || 0,
           employer_total: row.tk_employer || 0,
           total: (row.tk_employee || 0) + (row.tk_employer || 0)
         }
       }}
    end)
  end

  @doc """
  Pengingat H+3 dan H+7 sesudah payday ke `payroll.manage` untuk
  lembaga yang belum terbayar (dedupe per run + lembaga + jarak).
  Pengingat relatif payday, bukan tenggat hukum. Idempoten.
  """
  def send_reminders(today \\ Attendance.jakarta_today()) do
    [3, 7]
    |> Enum.flat_map(fn offset ->
      payday = Date.add(today, -offset)

      runs =
        Repo.all(
          from r in Run,
            where: r.status == "published" and r.payday_date == ^payday,
            order_by: [asc: r.id]
        )

      Enum.flat_map(runs, fn run ->
        recaps = recaps_by_institution(run.id)

        Enum.flat_map(@institutions, fn institution ->
          recap = recaps[institution]

          if recap && recap.status == "terbayar" do
            []
          else
            [Events.bpjs_recap_reminder(run, institution, offset)]
          end
        end)
      end)
    end)
    |> Notifications.merge_results()
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {parsed, ""} -> parsed
      _other -> nil
    end
  end

  defp parse_id(_id), do: nil
end
