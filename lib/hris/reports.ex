defmodule Hris.Reports do
  @moduledoc """
  Export/laporan (Sprint 11 FR-09): enam laporan operasional dari
  layar HR yang sudah ada — absensi, lembur, cuti (+ saldo),
  payroll, data karyawan, pemantauan Harian 21 hari — dalam
  CSV/XLSX/PDF (OI-14), hanya HR + System Admin secara bawaan
  (OI-16).

  Prinsip: satu dataset per laporan dari query sumber yang sama
  dengan layar (NFR-09, angka file = angka layar), dirender tiga
  formatter terpisah. Setiap unduhan tercatat di
  `report_export_logs` sebelum berkas dikirim. Batas: rentang
  tanggal maks #{366} hari, baris data maks #{50_000} per berkas;
  melewati batas ditolak jelas, tidak ada file terpotong diam-diam.
  """

  import Ecto.Query, warn: false

  alias Hris.{
    Appraisal,
    Attendance,
    Bpjs,
    Employees,
    Leave,
    Overtime,
    Payroll,
    Offboarding,
    Onboarding,
    Loans,
    Recruitment,
    Reimbursements,
    Safety,
    ShiftSwaps,
    Thr,
    Repo,
    Training
  }

  alias Hris.Attendance.Attendance, as: AttendanceRecord
  alias Hris.Employees.Employee
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Payroll.{Payslip, Run}
  alias Hris.Reports.{Csv, Dataset, ExportLog, Pdf, Xlsx}

  @max_range_days 366
  @max_rows 50_000

  @report_keys ~w(absensi lembur cuti payroll pph21 bpjs thr karyawan harian21 rekrutmen appraisal pelatihan onboarding offboarding tukar_shift k3 reimbursement kasbon)
  @formats ~w(csv xlsx pdf)

  # Dataset CSV terpisah per laporan ganda: {dataset_param, audit_report}
  @csv_datasets %{
    "lembur" => %{"pengajuan" => "lembur", "ringkasan" => "lembur_ringkasan"},
    "cuti" => %{"pengajuan" => "cuti", "saldo" => "cuti_saldo"},
    "payroll" => %{"slip" => "payroll", "belum_ada_slip" => "payroll_belum_ada_slip"},
    "bpjs" => %{"ringkasan" => "bpjs_ringkasan", "karyawan" => "bpjs"},
    "thr" => %{
      "karyawan" => "thr",
      "ringkasan" => "thr_ringkasan",
      "belum_berhak" => "thr_belum_berhak"
    },
    "pph21" => %{
      "rekap" => "pph21",
      "bpmp" => "pph21_bpmp",
      "bpa1" => "pph21_bpa1",
      "bp21" => "pph21_bp21",
      "tahunan" => "pph21_tahunan"
    },
    "appraisal" => %{"hasil" => "appraisal", "distribusi" => "appraisal_distribusi"},
    "pelatihan" => %{
      "sesi" => "pelatihan_sesi",
      "peserta" => "pelatihan_peserta",
      "kepatuhan" => "pelatihan_kepatuhan"
    },
    "onboarding" => %{
      "daftar" => "onboarding",
      "tugas" => "onboarding_tugas"
    },
    "offboarding" => %{
      "daftar" => "offboarding",
      "tugas" => "offboarding_tugas"
    },
    "tukar_shift" => %{
      "daftar" => "tukar_shift",
      "distribusi" => "tukar_shift_distribusi"
    },
    "k3" => %{
      "daftar" => "k3",
      "capa" => "k3_capa"
    },
    "reimbursement" => %{
      "klaim" => "reimbursement",
      "kategori" => "reimbursement_kategori",
      "karyawan" => "reimbursement_karyawan"
    },
    "kasbon" => %{
      "aktif" => "kasbon_aktif",
      "potongan" => "kasbon_potongan",
      "menunggak" => "kasbon_menunggak"
    }
  }

  @titles %{
    "absensi" => "Laporan Absensi",
    "lembur" => "Laporan Lembur",
    "cuti" => "Laporan Cuti",
    "payroll" => "Laporan Payroll",
    "pph21" => "Laporan PPh 21 (TER)",
    "bpjs" => "Rekap BPJS",
    "thr" => "Laporan THR",
    "karyawan" => "Laporan Data Karyawan",
    "harian21" => "Laporan Pemantauan Harian 21 Hari",
    "rekrutmen" => "Laporan Rekrutmen",
    "appraisal" => "Laporan Appraisal",
    "pelatihan" => "Laporan Pelatihan",
    "onboarding" => "Laporan Onboarding",
    "offboarding" => "Laporan Offboarding",
    "tukar_shift" => "Laporan Tukar Shift",
    "k3" => "Laporan K3",
    "reimbursement" => "Laporan Reimbursement",
    "kasbon" => "Laporan Kasbon"
  }

  @orientations %{
    "absensi" => :landscape,
    "lembur" => :landscape,
    "cuti" => :landscape,
    "payroll" => :landscape,
    "pph21" => :landscape,
    "bpjs" => :landscape,
    "thr" => :landscape,
    "karyawan" => :portrait,
    "harian21" => :portrait,
    "rekrutmen" => :landscape,
    "appraisal" => :landscape,
    "pelatihan" => :landscape,
    "onboarding" => :landscape,
    "offboarding" => :landscape,
    "tukar_shift" => :landscape,
    "k3" => :landscape,
    "reimbursement" => :landscape,
    "kasbon" => :landscape
  }

  @source_paths %{
    "absensi" => "/hr/absensi",
    "lembur" => "/hr/lembur",
    "cuti" => "/hr/cuti",
    "payroll" => "/hr/penggajian",
    "pph21" => "/hr/penggajian",
    "bpjs" => "/hr/penggajian/rekap-bpjs",
    "thr" => "/hr/penggajian/thr",
    "karyawan" => "/hr/karyawan",
    "harian21" => "/hr/harian-21",
    "rekrutmen" => "/hr/rekrutmen",
    "appraisal" => "/hr/appraisal",
    "pelatihan" => "/hr/pelatihan",
    "onboarding" => "/hr/onboarding",
    "offboarding" => "/hr/offboarding",
    "tukar_shift" => "/hr/tukar-shift",
    "k3" => "/hr/k3",
    "reimbursement" => "/hr/reimbursement",
    "kasbon" => "/hr/kasbon"
  }

  def report_keys, do: @report_keys
  def formats, do: @formats
  def max_rows, do: @max_rows
  def max_range_days, do: @max_range_days
  def title(report), do: Map.get(@titles, report, "Laporan")
  def source_path(report), do: Map.get(@source_paths, report, "/hr")

  @doc "Permission yang dituntut laporan ini (payroll terpisah, memuat gaji)."
  def permission_for("payroll"), do: "reports.export_payroll"
  # PPh 21 (Sprint 19 FR-17): nominal pajak setara payroll,
  # permission yang sama, bukan reports.export biasa.
  def permission_for("pph21"), do: "reports.export_payroll"
  # Rekap BPJS (Sprint 23 FR-23): memuat dasar upah, permission
  # yang sama dengan payroll.
  def permission_for("bpjs"), do: "reports.export_payroll"
  # Laporan THR (Sprint 23 FR-22): memuat dasar upah + nominal THR,
  # permission yang sama dengan payroll.
  def permission_for("thr"), do: "reports.export_payroll"
  # Reimbursement (Sprint 24 FR-24): nominal keuangan karyawan,
  # permission payroll + reimbursement.manage (permissions_for).
  def permission_for("reimbursement"), do: "reports.export_payroll"
  # Kasbon (Sprint 24 FR-25): nominal utang karyawan, permission
  # payroll + loans.manage (permissions_for), tanpa alasan.
  def permission_for("kasbon"), do: "reports.export_payroll"
  # Appraisal memuat nilai: permission export tersendiri setara
  # payroll, tidak cukup reports.export biasa (Sprint 15 §11.2).
  def permission_for("appraisal"), do: "reports.export_appraisal"
  def permission_for(_report), do: "reports.export"

  @doc """
  Semua permission yang wajib dimiliki (Sprint 14: rekrutmen
  menuntut reports.export DAN recruitment.view — data pelamar
  orang luar, tanpa kontak/nominal/catatan di dataset).
  """
  def permissions_for("rekrutmen"), do: ["reports.export", "recruitment.view"]

  # Pelatihan (Sprint 16 §11.2): reports.export DAN training.view —
  # memuat nilai peserta + biaya sesi, khusus pemegang izin modul.
  def permissions_for("pelatihan"), do: ["reports.export", "training.view"]

  # Onboarding (Sprint 17 §9): reports.export DAN onboarding.view;
  # tanpa catatan tugas/alasan lewati di dataset.
  def permissions_for("onboarding"), do: ["reports.export", "onboarding.view"]

  # Offboarding (Sprint 18 §10.4): reports.export DAN
  # offboarding.view; jenis keluar sebagai kategori turnover,
  # tanpa rincian alasan/catatan/snapshot cuti di dataset.
  def permissions_for("offboarding"), do: ["reports.export", "offboarding.view"]

  # Tukar shift (Sprint 20 §12): reports.export DAN
  # shift_swaps.view; tanpa alasan tukar/penolakan/pembatalan.
  def permissions_for("tukar_shift"), do: ["reports.export", "shift_swaps.view"]

  # K3 (Sprint 21 §11): reports.export DAN k3.view; tanpa nama
  # korban/bagian tubuh/pelapor/saksi/uraian bebas.
  def permissions_for("k3"), do: ["reports.export", "k3.view"]
  # Reimbursement: reports.export_payroll DAN reimbursement.manage;
  # tanpa keperluan detail/bukti di dataset.
  def permissions_for("reimbursement"), do: ["reports.export_payroll", "reimbursement.manage"]
  # Kasbon: reports.export_payroll DAN loans.manage; tanpa
  # alasan keperluan di dataset.
  def permissions_for("kasbon"), do: ["reports.export_payroll", "loans.manage"]
  def permissions_for(report), do: [permission_for(report)]

  @doc """
  Bangun berkas laporan dari parameter query (string map).

  Mengembalikan `{:ok, %{binary, file_name, content_type, datasets,
  filters, report, format}}` atau `{:error, pesan}` untuk parameter
  tidak valid / melewati batas. Audit ditulis terpisah lewat
  `log_export!/3` sebelum berkas dikirim controller.
  """
  def build_file(report, params, actor)
      when report in @report_keys and is_map(params) do
    format = params["format"]

    cond do
      format not in @formats ->
        {:error, "Format laporan tidak dikenal. Pilih CSV, XLSX, atau PDF."}

      true ->
        with {:ok, built} <- build_datasets(report, params, actor),
             {:ok, datasets} <-
               select_datasets(report, format, params["dataset"], built.datasets),
             :ok <- check_row_limit(datasets) do
          file_name = file_name(report, format, params["dataset"], built.file_filter)
          binary = render(format, datasets, report, built, actor)

          {:ok,
           %{
             binary: binary,
             file_name: file_name,
             content_type: content_type(format),
             datasets: datasets,
             filters: built.filters,
             report: report,
             format: format
           }}
        end
    end
  end

  def build_file(_report, _params, _actor), do: {:error, :not_found}

  defp content_type("csv"), do: "text/csv"

  defp content_type("xlsx"),
    do: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

  defp content_type("pdf"), do: "application/pdf"

  defp render("csv", [dataset], _report, _built, _actor), do: Csv.render(dataset)
  defp render("xlsx", datasets, _report, _built, _actor), do: Xlsx.render(datasets)

  defp render("pdf", datasets, report, built, actor) do
    Pdf.render(datasets,
      title: title(report),
      orientation: Map.fetch!(@orientations, report),
      filter_summary: built.filter_summary,
      downloaded_at: Attendance.to_jakarta(Attendance.utc_now()),
      actor: actor.email,
      note: built.note
    )
  end

  # CSV dataset ganda = dua berkas terpisah; parameter `dataset`
  # memilih salah satu. XLSX/PDF memuat semua dataset.
  defp select_datasets(report, "csv", dataset_param, datasets) do
    case Map.get(@csv_datasets, report) do
      nil ->
        {:ok, datasets}

      choices ->
        case Map.fetch(choices, dataset_param || "") do
          {:ok, audit_key} ->
            {:ok, Enum.filter(datasets, &(&1.key == audit_key))}

          :error ->
            {:error,
             "Laporan ini punya beberapa dataset CSV (#{choices |> Map.keys() |> Enum.sort() |> Enum.join(", ")}); pilih salah satu."}
        end
    end
  end

  defp select_datasets("appraisal", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key in ["appraisal_distribusi", "appraisal_ringkasan"]))}
  end

  defp select_datasets("appraisal", "xlsx", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key in ["appraisal", "appraisal_distribusi"]))}
  end

  # PDF pelatihan hanya ringkasan sesi + kepatuhan per katalog;
  # rincian peserta hanya CSV/XLSX (Sprint 16 §11.2).
  defp select_datasets("pelatihan", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key in ["pelatihan_sesi", "pelatihan_kepatuhan_ringkasan"]))}
  end

  defp select_datasets("pelatihan", "xlsx", _dataset_param, datasets) do
    {:ok,
     Enum.filter(
       datasets,
       &(&1.key in ["pelatihan_sesi", "pelatihan_peserta", "pelatihan_kepatuhan"])
     )}
  end

  # PDF onboarding hanya daftar ringkas; rincian tugas CSV/XLSX.
  defp select_datasets("onboarding", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "onboarding"))}
  end

  # PDF offboarding hanya daftar ringkas; rincian tugas CSV/XLSX.
  defp select_datasets("offboarding", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "offboarding"))}
  end

  # PDF tukar shift hanya ringkas distribusi status per
  # departemen; daftar per pengajuan CSV/XLSX (Sprint 20 §12).
  defp select_datasets("tukar_shift", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "tukar_shift_distribusi"))}
  end

  # PDF K3 hanya ringkasan statistik; daftar + CAPA CSV/XLSX
  # (Sprint 21 §11).
  defp select_datasets("k3", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "k3_statistik"))}
  end

  defp select_datasets("k3", "xlsx", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key in ["k3", "k3_capa", "k3_statistik"]))}
  end

  # PDF PPh 21 hanya rekap per masa ringkas; berkas siap converter
  # BPMP/BPA1/BP21 + rekap tahunan hanya CSV/XLSX (Sprint 19 §7).
  defp select_datasets("pph21", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "pph21"))}
  end

  # PDF rekap BPJS hanya ringkasan per lembaga; rincian per
  # karyawan hanya CSV/XLSX (Sprint 23 FR-23 §5.2).
  defp select_datasets("bpjs", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "bpjs_ringkasan"))}
  end

  # PDF laporan THR hanya ringkasan run; rincian per karyawan +
  # belum berhak hanya CSV/XLSX (FR-22 §9).
  defp select_datasets("thr", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "thr_ringkasan"))}
  end

  # PDF reimbursement hanya ringkasan per kategori + per
  # karyawan; rincian per klaim hanya CSV/XLSX (FR-24).
  defp select_datasets("reimbursement", "pdf", _dataset_param, datasets) do
    {:ok,
     Enum.filter(datasets, &(&1.key in ["reimbursement_kategori", "reimbursement_karyawan"]))}
  end

  # PDF kasbon hanya aktif + sisa ringkas; potongan per periode
  # + menunggak rincian hanya CSV/XLSX (FR-25).
  defp select_datasets("kasbon", "pdf", _dataset_param, datasets) do
    {:ok, Enum.filter(datasets, &(&1.key == "kasbon_aktif"))}
  end

  defp select_datasets(_report, _format, _dataset_param, datasets), do: {:ok, datasets}

  defp check_row_limit(datasets) do
    total = datasets |> Enum.map(&Dataset.row_count/1) |> Enum.sum()

    if total > @max_rows do
      {:error,
       "Laporan berisi #{total} baris, melebihi batas #{@max_rows} baris per berkas. Persempit filter (periode/departemen) lalu coba lagi."}
    else
      :ok
    end
  end

  defp file_name(report, format, dataset_param, file_filter) do
    now = Attendance.to_jakarta(Attendance.utc_now())
    stamp = Calendar.strftime(now, "%Y%m%d-%H%M")
    dataset_part = if dataset_param in [nil, ""], do: "", else: "-#{dataset_param}"
    filter_part = if file_filter in [nil, ""], do: "", else: "-#{file_filter}"

    "hris-#{report}#{dataset_part}#{filter_part}-#{stamp}.#{format}"
  end

  @doc """
  Tulis audit unduhan (satu baris per dataset dalam berkas) sebelum
  berkas dikirim. Gagal tulis = exception, unduhan ikut gagal.
  """
  def log_export!(actor, %{
        datasets: datasets,
        format: format,
        filters: filters,
        file_name: file_name
      }) do
    Enum.map(datasets, fn dataset ->
      %ExportLog{}
      |> ExportLog.changeset(%{
        actor_id: actor.id,
        report: dataset.key,
        format: format,
        filters: filters,
        row_count: Dataset.row_count(dataset),
        file_name: file_name
      })
      |> Repo.insert!()
    end)
  end

  @doc "Audit unduhan terakhir untuk Setting → Audit (System Admin)."
  def list_export_logs(limit \\ 100) do
    ExportLog
    |> order_by([l], desc: l.inserted_at, desc: l.id)
    |> limit(^limit)
    |> preload([:actor])
    |> Repo.all()
  end

  ## Pembentuk dataset per laporan

  defp build_datasets("absensi", params, _actor), do: build_absensi(params)
  defp build_datasets("lembur", params, _actor), do: build_lembur(params)
  defp build_datasets("cuti", params, actor), do: build_cuti(params, actor)
  defp build_datasets("payroll", params, _actor), do: build_payroll(params)
  defp build_datasets("pph21", params, _actor), do: build_pph21(params)
  defp build_datasets("bpjs", params, _actor), do: build_bpjs(params)
  defp build_datasets("thr", params, _actor), do: build_thr(params)
  defp build_datasets("karyawan", params, _actor), do: build_karyawan(params)
  defp build_datasets("harian21", params, _actor), do: build_harian21(params)
  defp build_datasets("rekrutmen", params, _actor), do: build_rekrutmen(params)
  defp build_datasets("appraisal", params, _actor), do: build_appraisal(params)
  defp build_datasets("pelatihan", params, _actor), do: build_pelatihan(params)
  defp build_datasets("onboarding", params, _actor), do: build_onboarding(params)
  defp build_datasets("offboarding", params, _actor), do: build_offboarding(params)
  defp build_datasets("tukar_shift", params, _actor), do: build_tukar_shift(params)
  defp build_datasets("k3", params, _actor), do: build_k3(params)
  defp build_datasets("reimbursement", params, _actor), do: build_reimbursement(params)
  defp build_datasets("kasbon", params, _actor), do: build_kasbon(params)

  defp build_absensi(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <- parse_date(params["date_from"], today, "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], date_from, "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, status} <-
           parse_choice(params["status"], ~w(tepat_waktu terlambat dikoreksi), "Status absensi") do
      records =
        Attendance.list_recap(
          date_from: date_from,
          date_to: date_to,
          department_id: department_id,
          status: status,
          search: params["search"],
          order: :asc,
          limit: @max_rows + 1
        )

      dataset = %Dataset{
        key: "absensi",
        sheet_name: "Absensi",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Tanggal", :date, 13},
            {"Shift", :text, 14},
            {"Check-in (WIB)", :time, 13},
            {"Check-out (WIB)", :time, 13},
            {"Status", :text, 14},
            {"Status GPS", :text, 30},
            {"Dikoreksi HR", :text, 13},
            {"Ada Selfie", :text, 11},
            {"Penanda", :text, 14}
          ]),
        rows: absensi_rows(records, date_from, date_to, department_id, status, params["search"])
      }

      {:ok,
       %{
         datasets: [dataset],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "department_id" => department_id,
             "status" => status,
             "search" => present(params["search"])
           }),
         file_filter: "#{Date.to_iso8601(date_from)}_#{Date.to_iso8601(date_to)}",
         filter_summary: "Periode #{format_date_id(date_from)} - #{format_date_id(date_to)}",
         note: nil
       }}
    end
  end

  # FR-21 §3.1: hari cuti khusus disetujui ditandai netral
  # "Cuti khusus" (tanpa jenis persis), termasuk hari tanpa baris
  # absensi, supaya tidak terbaca alpha/hilang.
  defp absensi_rows(records, date_from, date_to, department_id, status, search) do
    special =
      Leave.approved_special_in_range(date_from, date_to, department_id: department_id)
      |> Enum.filter(fn request ->
        term = String.trim(to_string(search || ""))

        term == "" or
          String.contains?(String.downcase(request.employee.name), String.downcase(term)) or
          String.contains?(request.employee.employee_code, term)
      end)

    special_days =
      MapSet.new(
        Enum.flat_map(special, fn request ->
          from = Enum.max([request.start_date, date_from], Date)
          to = Enum.min([request.end_date, date_to], Date)
          Enum.map(Date.range(from, to), &{request.employee_id, &1})
        end)
      )

    attendance_days = MapSet.new(Enum.map(records, &{&1.employee_id, &1.attendance_date}))

    marker_rows =
      if status do
        []
      else
        Enum.flat_map(special, fn request ->
          from = Enum.max([request.start_date, date_from], Date)
          to = Enum.min([request.end_date, date_to], Date)

          from
          |> Date.range(to)
          |> Enum.reject(&MapSet.member?(attendance_days, {request.employee_id, &1}))
          |> Enum.map(fn date ->
            [
              request.employee.employee_code,
              request.employee.name,
              department_name(request.employee),
              date,
              nil,
              nil,
              nil,
              "Cuti khusus",
              nil,
              "Tidak",
              "Tidak",
              "Cuti khusus"
            ]
          end)
        end)
      end

    (Enum.map(records, &absensi_row(&1, special_days)) ++ marker_rows)
    |> Enum.sort_by(fn row -> {Date.to_erl(Enum.at(row, 3)), Enum.at(row, 1)} end)
  end

  defp absensi_row(%AttendanceRecord{} = record, special_days) do
    [
      record.employee.employee_code,
      record.employee.name,
      department_name(record.employee),
      record.attendance_date,
      record.shift && record.shift.name,
      jakarta(record.check_in_at),
      jakarta(record.check_out_at),
      AttendanceRecord.status_label(record.status),
      AttendanceRecord.gps_status_label(record.gps_status),
      yes_no(record.corrected_at != nil),
      yes_no(record.selfie_key not in [nil, ""]),
      if(MapSet.member?(special_days, {record.employee_id, record.attendance_date}),
        do: "Cuti khusus"
      )
    ]
  end

  defp build_lembur(params) do
    with {:ok, month} <- parse_month(params["month"]),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, status} <-
           parse_choice(
             params["status"],
             ~w(menunggu_atasan menunggu_hr disetujui ditolak),
             "Status lembur"
           ) do
      requests =
        Overtime.list_requests(status: status, month: month, department_id: department_id)

      totals = Overtime.approved_totals_by_employee(month, department_id: department_id)

      pengajuan = %Dataset{
        key: "lembur",
        sheet_name: "Pengajuan",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Tanggal Mulai", :date, 13},
            {"Jam Mulai (WIB)", :time, 13},
            {"Jam Selesai (WIB)", :time, 13},
            {"Durasi (menit)", :integer, 13},
            {"Durasi", :text, 16},
            {"Mode Tarif", :text, 12},
            {"Jenis Hari", :text, 18},
            {"Status", :text, 16},
            {"Atasan Langsung", :text, 24},
            {"Tanpa Atasan", :text, 12},
            {"Diputuskan Atasan Oleh", :text, 26},
            {"Diputuskan Atasan Pada", :datetime, 18},
            {"Diputuskan HR Oleh", :text, 26},
            {"Diputuskan HR Pada", :datetime, 18},
            {"Alasan Pengajuan", :text, 34},
            {"Alasan Penolakan", :text, 34}
          ]),
        # PDF ringkas: tanpa kolom alasan/penyetuju.
        pdf_columns: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
        rows: Enum.map(requests, &lembur_row/1)
      }

      ringkasan = %Dataset{
        key: "lembur_ringkasan",
        sheet_name: "Ringkasan",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Bulan", :text, 11},
            {"Total Menit Disetujui", :integer, 20},
            {"Total Jam Disetujui", :decimal, 20}
          ]),
        rows:
          Enum.map(totals, fn %{employee: employee, minutes: minutes} ->
            [
              employee.employee_code,
              employee.name,
              department_name(employee),
              month,
              minutes,
              minutes / 60
            ]
          end)
      }

      {:ok,
       %{
         datasets: [pengajuan, ringkasan],
         filters:
           compact_filters(%{
             "month" => month,
             "department_id" => department_id,
             "status" => status
           }),
         file_filter: month,
         filter_summary: "Bulan #{month}",
         note: "PDF ringkas: kolom alasan dan penyetuju hanya di CSV/XLSX."
       }}
    end
  end

  defp lembur_row(%OvertimeRequest{} = request) do
    minutes = OvertimeRequest.planned_minutes(request)
    start_jakarta = jakarta(request.planned_start_at)

    [
      request.employee.employee_code,
      request.employee.name,
      department_name(request.employee),
      NaiveDateTime.to_date(start_jakarta),
      start_jakarta,
      jakarta(request.planned_end_at),
      minutes,
      Overtime.format_minutes(minutes),
      OvertimeRequest.rate_mode_label(request.rate_mode),
      OvertimeRequest.day_type_label(request.day_type),
      OvertimeRequest.status_label(request.status),
      request.supervisor && request.supervisor.name,
      yes_no(OvertimeRequest.without_supervisor?(request)),
      request.supervisor_decided_by && request.supervisor_decided_by.email,
      jakarta(request.supervisor_decided_at),
      request.hr_decided_by && request.hr_decided_by.email,
      jakarta(request.hr_decided_at),
      request.reason,
      request.rejection_reason
    ]
  end

  defp build_cuti(params, actor) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <- parse_optional_date(params["date_from"], "Tanggal mulai"),
         {:ok, date_to} <- parse_optional_date(params["date_to"], "Tanggal selesai"),
         :ok <- check_optional_range(date_from, date_to),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, status} <-
           parse_choice(
             params["status"],
             ~w(menunggu_atasan menunggu_hr disetujui ditolak dibatalkan),
             "Status cuti"
           ),
         {:ok, leave_type} <-
           parse_choice(
             params["leave_type"],
             ~w(tahunan sakit izin_mendadak khusus) ++ LeaveRequest.special_types(),
             "Jenis cuti"
           ),
         {:ok, year} <- parse_year(params["year"], today.year) do
      requests =
        Leave.list_requests(
          status: status,
          leave_type: leave_type,
          department_id: department_id,
          date_from: date_from,
          date_to: date_to
        )

      balances = Leave.list_balance_rows(year, department_id: department_id)

      pengajuan = %Dataset{
        key: "cuti",
        sheet_name: "Pengajuan",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Jenis Cuti", :text, 16},
            {"Tanggal Mulai", :date, 13},
            {"Tanggal Selesai", :date, 13},
            {"Jumlah Hari", :integer, 12},
            {"Status", :text, 16},
            {"Atasan Langsung", :text, 24},
            {"Tanpa Atasan", :text, 12},
            {"Diputuskan Atasan Oleh", :text, 26},
            {"Diputuskan Atasan Pada", :datetime, 18},
            {"Diputuskan HR Oleh", :text, 26},
            {"Diputuskan HR Pada", :datetime, 18},
            {"Saldo Bawaan Terpakai", :integer, 20},
            {"Saldo Tahun Berjalan Terpakai", :integer, 26},
            {"Ada Surat Dokter", :text, 16},
            {"Alasan", :text, 34},
            {"Alasan Penolakan", :text, 34}
          ]),
        pdf_columns: [0, 1, 2, 3, 4, 5, 6, 7, 14, 15],
        rows:
          Enum.map(
            requests,
            &cuti_row(&1, Hris.Authorization.can?(actor, "leave.view"))
          )
      }

      saldo = %Dataset{
        key: "cuti_saldo",
        sheet_name: "Saldo",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Status Karyawan", :text, 15},
            {"Tahun", :integer, 9},
            {"Jatah Tahunan", :integer, 14},
            {"Bawaan (carryover)", :integer, 18},
            {"Bawaan Terpakai", :integer, 16},
            {"Sisa Bawaan", :integer, 12},
            {"Bawaan Hangus Pada", :date, 18},
            {"Terpakai Tahun Berjalan", :integer, 22},
            {"Sisa Tahun Berjalan", :integer, 20},
            {"Total Sisa", :integer, 12},
            {"Catatan", :text, 30}
          ]),
        rows: Enum.map(balances, &saldo_row/1)
      }

      {:ok,
       %{
         datasets: [pengajuan, saldo],
         filters:
           compact_filters(%{
             "date_from" => date_from && Date.to_iso8601(date_from),
             "date_to" => date_to && Date.to_iso8601(date_to),
             "department_id" => department_id,
             "status" => status,
             "leave_type" => leave_type,
             "year" => year
           }),
         file_filter: Integer.to_string(year),
         filter_summary: "Saldo tahun #{year}",
         note: "PDF ringkas: kolom alasan dan penyetuju hanya di CSV/XLSX."
       }}
    end
  end

  # FR-21 §3.5: tanpa leave.view, jenis khusus tampil gabungan
  # "Cuti khusus" dan alasan bebas disembunyikan.
  defp cuti_row(%LeaveRequest{} = request, can_view_leave?) do
    special? = LeaveRequest.special?(request.leave_type)

    [
      request.employee.employee_code,
      request.employee.name,
      department_name(request.employee),
      if(special? and not can_view_leave?,
        do: "Cuti khusus",
        else: LeaveRequest.leave_type_label(request.leave_type)
      ),
      request.start_date,
      request.end_date,
      request.days,
      LeaveRequest.status_label(request.status),
      request.supervisor && request.supervisor.name,
      yes_no(LeaveRequest.without_supervisor?(request)),
      request.supervisor_decided_by && request.supervisor_decided_by.email,
      jakarta(request.supervisor_decided_at),
      request.hr_decided_by && request.hr_decided_by.email,
      jakarta(request.hr_decided_at),
      request.carryover_days_used,
      request.entitlement_days_used,
      yes_no(request.attachment_key not in [nil, ""]),
      if(special? and not can_view_leave?, do: nil, else: request.reason),
      request.rejection_reason
    ]
  end

  defp saldo_row(row) do
    catatan =
      cond do
        row.daily_tbd? -> "Hak cuti Harian TBD (OI-09)"
        not row.balance_created? -> "Saldo belum dibuat sistem"
        true -> nil
      end

    [
      row.employee.employee_code,
      row.employee.name,
      department_name(row.employee),
      Employee.status_label(row.employee.status),
      row.year,
      row.entitlement_days,
      row.carryover_days,
      row.carryover_used_days,
      row.carryover_remaining,
      row.carryover_expires_on,
      row.used_days,
      row.entitlement_remaining,
      row.total_remaining,
      catatan
    ]
  end

  defp build_payroll(params) do
    with {:ok, run} <- parse_run(params["run_id"]),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      payslips =
        Payslip
        |> where([p], p.payroll_run_id == ^run.id)
        |> join(:inner, [p], e in assoc(p, :employee))
        |> filter_employee_department(department_id)
        |> order_by([_p, e], asc: e.name)
        |> preload(employee: [:department])
        |> Repo.all()

      missing =
        run
        |> Payroll.missing_config_employees()
        |> Enum.map(fn %{employee: employee} = entry ->
          %{entry | employee: Repo.preload(employee, :department)}
        end)
        |> Enum.filter(fn %{employee: employee} ->
          is_nil(department_id) or employee.department_id == department_id
        end)

      columns =
        Dataset.columns([
          {"Kode Karyawan", :text, 14},
          {"Nama", :text, 26},
          {"Departemen", :text, 20},
          {"Status Karyawan", :text, 15},
          {"Hari Hadir", :integer, 11},
          {"Gaji Pokok", :money, 15},
          {"Tunjangan", :money, 15},
          {"Upah Harian Total", :money, 18},
          {"Uang Makan", :money, 15},
          {"Uang Transport", :money, 15},
          {"Lembur (menit)", :integer, 14},
          {"Lembur (Rp)", :money, 15},
          {"Bruto", :money, 15},
          {"Dasar Upah BPJS", :money, 16},
          {"BPJS Kesehatan Karyawan", :money, 22},
          {"BPJS Kesehatan Perusahaan", :money, 24},
          {"BPJS JHT Karyawan", :money, 18},
          {"BPJS JHT Perusahaan", :money, 20},
          {"BPJS JP Karyawan", :money, 17},
          {"BPJS JP Perusahaan", :money, 19},
          {"BPJS JKK Perusahaan", :money, 20},
          {"BPJS JKM Perusahaan", :money, 20},
          {"Total BPJS Karyawan", :money, 20},
          {"Total BPJS Perusahaan", :money, 22},
          {"PPh 21", :money, 15},
          {"Bersih", :money, 15},
          {"Penyesuaian Penambah", :money, 20},
          {"Penyesuaian Pengurang", :money, 20},
          {"Baris Penyesuaian", :text, 50},
          {"Incomplete", :text, 12},
          {"Peringatan", :text, 40}
        ])

      # Sprint 22 §9: baris penyesuaian bernama di export slip
      # (tanpa alasan), total penyesuaian, status persetujuan +
      # maker/pemeriksa di ringkasan filter.
      adjustments_by_employee =
        run
        |> Payroll.list_adjustments()
        |> Enum.group_by(& &1.employee_id)

      rows =
        Enum.map(payslips, fn slip ->
          payroll_row(slip, Map.get(adjustments_by_employee, slip.employee_id, []))
        end)

      maker_email = user_email(run.last_edited_by_id || run.created_by_id)
      checker_email = user_email(run.approved_by_id)

      slip = %Dataset{
        key: "payroll",
        sheet_name: "Slip",
        columns: columns,
        # PDF ringkasan saja: rincian komponen hanya CSV/XLSX.
        pdf_columns: [0, 1, 2, 4, 12, 22, 24, 25, 29],
        rows: rows,
        total_row: payroll_total_row(rows)
      }

      belum_ada_slip = %Dataset{
        key: "payroll_belum_ada_slip",
        sheet_name: "Belum Ada Slip",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Alasan", :text, 50}
          ]),
        rows:
          Enum.map(missing, fn %{employee: employee, reasons: reasons} ->
            [
              employee.employee_code,
              employee.name,
              department_name(employee),
              Enum.join(reasons, "; ")
            ]
          end)
      }

      status_label = String.downcase(Run.status_label(run.status))

      {:ok,
       %{
         datasets: [slip, belum_ada_slip],
         filters:
           compact_filters(%{
             "run_id" => run.id,
             "department_id" => department_id,
             "run_status" => run.status
           }),
         file_filter:
           "#{Date.to_iso8601(run.period_start)}_#{Date.to_iso8601(run.period_end)}-#{status_label}",
         filter_summary:
           "Periode #{format_date_id(run.period_start)} - #{format_date_id(run.period_end)}, " <>
             "gajian #{format_date_id(run.payday_date)}, status #{Run.status_label(run.status)}, " <>
             "maker #{maker_email || "-"}, pemeriksa #{checker_email || "-"}",
         note:
           "Status persetujuan: #{Run.status_label(run.status)}; maker #{maker_email || "-"}; " <>
             "pemeriksa #{checker_email || "-"}. PDF ringkasan; rincian komponen hanya di CSV/XLSX."
       }}
    end
  end

  # Laporan PPh 21 per masa pajak (Sprint 19 FR-17 §7): rekap masa
  # dari run terpilih + tiga berkas XLSX siap converter Coretax
  # (BPMP masa pegawai tetap, BPA1 masa terakhir pegawai tetap,
  # BP21 pegawai tidak tetap) + rekap tahunan per karyawan.
  # Kolom identitas (NPWP/NIK) dikosongkan untuk dilengkapi HR dari
  # data perusahaan — nomor penuh memang tidak disimpan (§4.3).
  # Nama kolom di sini generik dan BELUM diverifikasi persis
  # terhadap template converter resmi DJP; HR wajib mencocokkan
  # template resmi sebelum unggah ke Coretax.
  @converter_note "Siap converter secara isi; kolom identitas (NPWP/NIK) dikosongkan " <>
                    "untuk dilengkapi HR dari data perusahaan. Nama kolom belum " <>
                    "diverifikasi persis template converter resmi DJP — cocokkan " <>
                    "template resmi Coretax sebelum unggah."

  defp build_pph21(params) do
    with {:ok, run} <- parse_run(params["run_id"]),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      slips = pph21_slips(run, department_id)
      masa = run.payday_date.month
      tahun = run.payday_date.year

      rekap_rows = Enum.map(slips, &pph21_rekap_row(&1, masa, tahun))

      rekap = %Dataset{
        key: "pph21",
        sheet_name: "Rekap Masa",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Masa Pajak", :integer, 11},
            {"Tahun Pajak", :integer, 12},
            {"Status PTKP", :text, 12},
            {"Kategori TER", :text, 13},
            {"Klasifikasi Pajak", :text, 24},
            {"Metode", :text, 26},
            {"Bruto Pajak", :money, 16},
            {"Tarif TER", :text, 11},
            {"PPh 21 Dipotong", :money, 17},
            {"Pengembalian PPh 21", :money, 19},
            {"Hasil Mesin", :money, 15},
            {"Override Manual", :text, 15},
            {"Masa Terakhir", :text, 14}
          ]),
        pdf_columns: [0, 1, 3, 5, 6, 8, 9, 11, 12],
        rows: rekap_rows,
        total_row: pph21_total_row(rekap_rows, [9, 11, 12, 13])
      }

      bpmp =
        converter_dataset(
          "pph21_bpmp",
          "BPMP",
          Enum.filter(slips, &(&1.tax_class == "pegawai_tetap" and not &1.tax_final_period)),
          masa,
          tahun
        )

      bpa1 =
        converter_dataset(
          "pph21_bpa1",
          "BPA1",
          Enum.filter(slips, &(&1.tax_class == "pegawai_tetap" and &1.tax_final_period)),
          masa,
          tahun
        )

      bp21 =
        converter_dataset(
          "pph21_bp21",
          "BP21",
          Enum.filter(slips, &(&1.tax_class in ["tidak_tetap_bulanan", "tidak_tetap_harian"])),
          masa,
          tahun
        )

      tahunan = pph21_annual_dataset(run, department_id)

      {:ok,
       %{
         datasets: [rekap, bpmp, bpa1, bp21, tahunan],
         filters:
           compact_filters(%{
             "run_id" => run.id,
             "department_id" => department_id,
             "run_status" => run.status,
             "masa_pajak" => masa,
             "tahun_pajak" => tahun
           }),
         file_filter: "masa-#{masa}-#{tahun}",
         filter_summary:
           "Masa pajak #{masa}/#{tahun} (gajian #{format_date_id(run.payday_date)}), " <>
             "status #{Run.status_label(run.status)}",
         note:
           "Total dipotong dikurangi pengembalian untuk dicocokkan dengan setoran masa. " <>
             @converter_note
       }}
    end
  end

  # Rekap BPJS per periode run (Sprint 23 FR-23 §5.2): dibaca dari
  # rincian bpjs_* slip lewat Hris.Bpjs.recap/1 (angka file = angka
  # layar Rekap BPJS, tidak hitung ulang). XLSX dua lembar
  # (ringkasan per lembaga + per karyawan), PDF ringkasan saja,
  # CSV per dataset. Tanpa nomor kepesertaan (tidak disimpan,
  # OI-77). Run belum terbit = pratinjau berlabel jelas.
  defp build_bpjs(params) do
    with {:ok, run} <- parse_run(params["run_id"]) do
      recap = Bpjs.recap(run)

      ringkasan_rows =
        Enum.map(Bpjs.institutions(), fn institution ->
          summary = recap.summary[institution]
          stored = recap.recaps[institution]

          [
            Bpjs.institution_label(institution),
            summary.participants,
            summary.employee_total,
            summary.employer_total,
            summary.total,
            if(stored, do: Bpjs.Recap.status_label(stored.status), else: "Belum dibayar"),
            stored && stored.paid_on,
            if(stored && stored.recorded_late, do: "Ya", else: "Tidak")
          ]
        end)

      ringkasan = %Dataset{
        key: "bpjs_ringkasan",
        sheet_name: "Ringkasan Lembaga",
        columns:
          Dataset.columns([
            {"Lembaga", :text, 26},
            {"Jumlah Peserta", :integer, 16},
            {"Porsi Karyawan", :money, 18},
            {"Porsi Perusahaan", :money, 20},
            {"Total Disetor", :money, 18},
            {"Status Bayar", :text, 16},
            {"Tanggal Bayar", :date, 15},
            {"Dicatat Susulan", :text, 16}
          ]),
        rows: ringkasan_rows,
        total_row: [
          "TOTAL",
          nil,
          recap.totals.employee_total,
          recap.totals.employer_total,
          recap.totals.total,
          nil,
          nil,
          nil
        ]
      }

      karyawan_rows = Enum.map(recap.rows, &bpjs_row/1)

      karyawan = %Dataset{
        key: "bpjs",
        sheet_name: "Per Karyawan",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Status Karyawan", :text, 15},
            {"Dasar Upah BPJS", :money, 16},
            {"Kesehatan Karyawan", :money, 20},
            {"Kesehatan Perusahaan", :money, 22},
            {"JHT Karyawan", :money, 16},
            {"JHT Perusahaan", :money, 18},
            {"JP Karyawan", :money, 15},
            {"JP Perusahaan", :money, 17},
            {"JKK Perusahaan", :money, 18},
            {"JKM Perusahaan", :money, 18},
            {"Total Karyawan (Rincian)", :money, 24},
            {"Total Perusahaan (Rincian)", :money, 26},
            {"Total Setor", :money, 16},
            {"Total BPJS Karyawan di Slip", :money, 26},
            {"Total BPJS Perusahaan di Slip", :money, 28},
            {"Selisih Karyawan", :money, 18},
            {"Selisih Perusahaan", :money, 20},
            {"Catatan", :text, 50}
          ]),
        rows: karyawan_rows,
        total_row: bpjs_total_row(recap)
      }

      preview_note =
        if recap.preview?,
          do:
            "PRATINJAU BELUM TERBIT — run #{Run.status_label(run.status)}, belum bisa ditandai terbayar. ",
          else: ""

      discrepancy_note =
        if recap.has_discrepancy?,
          do:
            "PERINGATAN SELISIH: rincian per program tidak sama dengan total slip/" <>
              "snapshot persetujuan — bereskan sebelum ditandai terbayar. ",
          else: ""

      {:ok,
       %{
         datasets: [ringkasan, karyawan],
         filters:
           compact_filters(%{
             "run_id" => run.id,
             "run_status" => run.status
           }),
         file_filter:
           "#{Date.to_iso8601(run.period_start)}_#{Date.to_iso8601(run.period_end)}-" <>
             String.downcase(Run.status_label(run.status)),
         filter_summary:
           "#{preview_note}Periode #{format_date_id(run.period_start)} - " <>
             "#{format_date_id(run.period_end)}, gajian #{format_date_id(run.payday_date)}, " <>
             "status #{Run.status_label(run.status)}",
         note:
           preview_note <>
             discrepancy_note <>
             "Rekap dibaca dari rincian BPJS slip, tidak dihitung ulang. " <>
             "Total beban perusahaan di luar gaji: #{Payroll.format_rupiah(recap.totals.employer_total)}. " <>
             "Nomor kepesertaan BPJS tidak disimpan sistem dan tidak diekspor. " <>
             "PDF ringkasan per lembaga saja; rincian per karyawan hanya di CSV/XLSX."
       }}
    end
  end

  defp bpjs_row(row) do
    [
      row.employee.employee_code,
      row.employee.name,
      Employee.status_label(row.employee_status),
      row.wage_base,
      row.programs.kesehatan.employee,
      row.programs.kesehatan.employer,
      row.programs.jht.employee,
      row.programs.jht.employer,
      row.programs.jp.employee,
      row.programs.jp.employer,
      row.programs.jkk.employer,
      row.programs.jkm.employer,
      row.employee_total,
      row.employer_total,
      row.total,
      row.slip_employee_total,
      row.slip_employer_total,
      row.diff_employee,
      row.diff_employer,
      row.note
    ]
  end

  defp bpjs_total_row(recap) do
    rows = recap.rows
    sum = fn fun -> rows |> Enum.map(fun) |> Enum.sum() end

    [
      "TOTAL",
      nil,
      nil,
      sum.(& &1.wage_base),
      sum.(& &1.programs.kesehatan.employee),
      sum.(& &1.programs.kesehatan.employer),
      sum.(& &1.programs.jht.employee),
      sum.(& &1.programs.jht.employer),
      sum.(& &1.programs.jp.employee),
      sum.(& &1.programs.jp.employer),
      sum.(& &1.programs.jkk.employer),
      sum.(& &1.programs.jkm.employer),
      recap.totals.employee_total,
      recap.totals.employer_total,
      recap.totals.total,
      recap.totals.slip_employee_total,
      recap.totals.slip_employer_total,
      recap.totals.slip_employee_total - recap.totals.employee_total,
      recap.totals.slip_employer_total - recap.totals.employer_total,
      nil
    ]
  end

  # Laporan THR per run (Sprint 23 FR-22 §9): dibaca dari snapshot
  # slip THR lewat Hris.Thr (angka file = angka layar THR).
  # XLSX tiga lembar (per karyawan, ringkasan, belum berhak/
  # pengecualian), PDF ringkasan saja, CSV per dataset. Izin
  # reports.export_payroll, audit unduhan pola FR-09.
  defp build_thr(params) do
    with {:ok, run} <- parse_thr_run(params["thr_run_id"] || params["run_id"]) do
      payslips = Thr.list_payslips(run)
      exclusions = Thr.list_exclusions(run)
      excluded_ids = Enum.map(exclusions, & &1.employee_id)
      totals = Thr.run_totals(run)

      recipients =
        Enum.filter(payslips, &(&1.kind == "penerima" and &1.employee_id not in excluded_ids))

      karyawan_rows = Enum.map(recipients, &thr_row(&1, run))

      karyawan = %Dataset{
        key: "thr",
        sheet_name: "Penerima THR",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Status Karyawan", :text, 15},
            {"Tanggal Masuk", :date, 14},
            {"Masa Kerja (bulan)", :integer, 18},
            {"Rumus", :text, 44},
            {"Dasar Upah Sebulan", :money, 20},
            {"Sumber Dasar Upah", :text, 28},
            {"Nominal Hitungan", :money, 18},
            {"Nominal Final", :money, 16},
            {"Dikoreksi", :text, 12},
            {"Alasan Koreksi", :text, 40},
            {"Tambah Manual Pasca-PHK", :text, 24},
            {"Tanggal Akhir Kerja", :date, 20},
            {"Penanda Dasar", :text, 44},
            {"Incomplete", :text, 12},
            {"Peringatan", :text, 44}
          ]),
        rows: karyawan_rows,
        total_row: [
          "TOTAL",
          nil,
          nil,
          nil,
          nil,
          nil,
          nil,
          nil,
          totals["calculated_total"],
          totals["final_total"],
          nil,
          nil,
          nil,
          nil,
          nil,
          nil,
          nil
        ]
      }

      maker_email = user_email(run.last_edited_by_id || run.created_by_id)
      checker_email = user_email(run.approved_by_id)

      ringkasan = %Dataset{
        key: "thr_ringkasan",
        sheet_name: "Ringkasan Run",
        columns:
          Dataset.columns([
            {"Hari Raya", :text, 24},
            {"Tahun", :integer, 10},
            {"Tanggal Hari Raya", :date, 18},
            {"Tanggal Bayar", :date, 16},
            {"Pengali", :text, 10},
            {"Kelompok Penerima", :text, 24},
            {"Status Run", :text, 22},
            {"Status Bayar", :text, 16},
            {"Tanggal Bayar Aktual", :date, 20},
            {"Jumlah Penerima", :integer, 16},
            {"Belum Berhak", :integer, 14},
            {"Dikecualikan", :integer, 14},
            {"Tambah Manual", :integer, 14},
            {"Incomplete", :integer, 12},
            {"Total Hitungan", :money, 18},
            {"Total Final", :money, 16},
            {"Maker", :text, 28},
            {"Pemeriksa", :text, 28}
          ]),
        rows: [
          [
            run.holiday_name,
            run.year,
            run.holiday_date,
            run.payment_date,
            Thr.Payslip.format_multiplier(run.multiplier_bp),
            Thr.Run.recipient_mode_label(run.recipient_mode),
            Thr.Run.status_label(run.status),
            Thr.Run.payment_status_label(run.payment_status),
            run.paid_on,
            totals["recipient_count"],
            totals["not_eligible_count"],
            totals["excluded_count"],
            totals["manual_addition_count"],
            totals["incomplete_count"],
            totals["calculated_total"],
            totals["final_total"],
            maker_email,
            checker_email
          ]
        ]
      }

      belum_berhak_rows =
        payslips
        |> Enum.filter(&(&1.kind == "belum_berhak"))
        |> Enum.map(fn slip ->
          [
            slip.employee.employee_code,
            slip.employee.name,
            "Belum berhak",
            slip.service_months,
            Enum.join(slip.warnings, "; ")
          ]
        end)

      exclusion_rows =
        Enum.map(exclusions, fn exclusion ->
          [
            exclusion.employee.employee_code,
            exclusion.employee.name,
            "Dikecualikan",
            nil,
            exclusion.reason
          ]
        end)

      belum_berhak = %Dataset{
        key: "thr_belum_berhak",
        sheet_name: "Belum Berhak & Pengecualian",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Kategori", :text, 16},
            {"Masa Kerja (bulan)", :integer, 18},
            {"Alasan/Peringatan", :text, 60}
          ]),
        rows: belum_berhak_rows ++ exclusion_rows
      }

      late_note =
        if Thr.Run.payment_late?(run) do
          "PERINGATAN: tanggal bayar lewat H-7 hari raya. "
        else
          ""
        end

      {:ok,
       %{
         datasets: [karyawan, ringkasan, belum_berhak],
         filters:
           compact_filters(%{
             "thr_run_id" => run.id,
             "run_status" => run.status,
             "holiday" => run.holiday_name,
             "year" => run.year
           }),
         file_filter:
           "#{run.year}-#{run.holiday_key}-" <>
             String.downcase(Thr.Run.status_label(run.status)),
         filter_summary:
           "THR #{run.holiday_name} #{run.year}, hari raya " <>
             "#{format_date_id(run.holiday_date)}, tanggal bayar " <>
             "#{format_date_id(run.payment_date)}, status " <>
             "#{Thr.Run.status_label(run.status)}",
         note:
           late_note <>
             "THR tidak dipotong pajak di slip THR; PPh 21 digabung ke bruto " <>
             "payroll bulan tanggal bayar (TER). PDF ringkasan saja; rincian " <>
             "per karyawan hanya di CSV/XLSX."
       }}
    end
  end

  defp thr_row(slip, run) do
    [
      slip.employee.employee_code,
      slip.employee.name,
      Employee.status_label(slip.employee_status),
      slip.hire_date,
      slip.service_months,
      Thr.Payslip.formula_label(slip, run.multiplier_bp),
      slip.wage_base_amount,
      Thr.Payslip.wage_base_source_label(slip.wage_base_source),
      slip.calculated_amount,
      slip.final_amount,
      yes_no(slip.amount_corrected),
      slip.correction_reason,
      yes_no(slip.manual_addition),
      slip.employment_end_date,
      slip.basis_note,
      yes_no(slip.incomplete),
      Enum.join(slip.warnings, "; ")
    ]
  end

  defp parse_thr_run(nil), do: {:error, "Run THR wajib dipilih."}
  defp parse_thr_run(""), do: {:error, "Run THR wajib dipilih."}

  defp parse_thr_run(value) do
    with {id, ""} <- Integer.parse(to_string(value)),
         %Thr.Run{} = run <- Repo.get(Thr.Run, id) do
      {:ok, run}
    else
      _ -> {:error, "Run THR tidak ditemukan."}
    end
  end

  defp pph21_slips(run, department_id) do
    Payslip
    |> where([p], p.payroll_run_id == ^run.id)
    |> join(:inner, [p], e in assoc(p, :employee))
    |> filter_employee_department(department_id)
    |> order_by([_p, e], asc: e.name)
    |> preload(employee: [:department])
    |> Repo.all()
  end

  defp pph21_rekap_row(slip, masa, tahun) do
    [
      slip.employee.employee_code,
      slip.employee.name,
      department_name(slip.employee),
      masa,
      tahun,
      slip.tax_ptkp_status && Payroll.Tax.ptkp_label(slip.tax_ptkp_status),
      slip.ter_category,
      slip.tax_class && Payroll.Tax.tax_class_label(slip.tax_class),
      Payslip.pph21_method_label(slip.pph21_method),
      slip.tax_gross_amount,
      slip.ter_rate_bp && Payroll.Tax.format_rate_bp(slip.ter_rate_bp),
      max(slip.pph21_amount, 0),
      max(-slip.pph21_amount, 0),
      slip.pph21_calculated,
      yes_no(slip.pph21_override),
      yes_no(slip.tax_final_period)
    ]
  end

  defp converter_dataset(key, sheet_name, slips, masa, tahun) do
    rows =
      Enum.map(slips, fn slip ->
        [
          # Identitas dikosongkan: dilengkapi HR dari data
          # perusahaan pada converter resmi (§4.3/§7).
          nil,
          slip.employee.name,
          masa,
          tahun,
          slip.tax_ptkp_status && Payroll.Tax.ptkp_label(slip.tax_ptkp_status),
          slip.ter_category,
          Payslip.pph21_method_label(slip.pph21_method),
          slip.tax_gross_amount,
          slip.ter_rate_bp && Payroll.Tax.format_rate_bp(slip.ter_rate_bp),
          max(slip.pph21_amount, 0),
          max(-slip.pph21_amount, 0),
          slip.tax_annual_gross,
          slip.tax_position_cost,
          slip.tax_employee_contributions,
          slip.tax_zakat,
          slip.tax_ptkp_amount,
          slip.tax_pkp,
          slip.tax_annual_pph21,
          slip.tax_previously_withheld
        ]
      end)

    %Dataset{
      key: key,
      sheet_name: sheet_name,
      note: @converter_note,
      columns:
        Dataset.columns([
          {"NPWP/NIK (dilengkapi HR)", :text, 24},
          {"Nama", :text, 26},
          {"Masa Pajak", :integer, 11},
          {"Tahun Pajak", :integer, 12},
          {"Status PTKP", :text, 12},
          {"Kategori TER", :text, 13},
          {"Metode", :text, 26},
          {"Bruto Pajak Masa Ini", :money, 20},
          {"Tarif TER", :text, 11},
          {"PPh 21 Dipotong", :money, 17},
          {"Pengembalian PPh 21", :money, 19},
          {"Bruto Setahun", :money, 16},
          {"Biaya Jabatan", :money, 15},
          {"Iuran JHT/JP Karyawan", :money, 21},
          {"Zakat", :money, 14},
          {"PTKP", :money, 15},
          {"PKP", :money, 15},
          {"PPh 21 Setahun", :money, 16},
          {"Sudah Dipotong Sebelumnya", :money, 25}
        ]),
      rows: rows,
      total_row: pph21_total_row(rows, [7, 9, 10])
    }
  end

  # Rekap tahunan per karyawan dari slip terbit tahun masa ini
  # (untuk diperiksa sebelum BPA1 dibuat di Coretax, §7).
  defp pph21_annual_dataset(run, department_id) do
    tahun = run.payday_date.year

    slips =
      Payslip
      |> join(:inner, [p], r in assoc(p, :payroll_run))
      |> join(:inner, [p, _r], e in assoc(p, :employee))
      |> where(
        [_p, r, _e],
        r.status == "published" and
          fragment("EXTRACT(YEAR FROM ?)::int", r.payday_date) == ^tahun
      )
      |> filter_employee_department_annual(department_id)
      |> order_by([_p, r, e], asc: e.name, asc: r.payday_date)
      |> preload(employee: [:department], payroll_run: [])
      |> Repo.all()

    rows =
      slips
      |> Enum.group_by(& &1.employee_id)
      |> Enum.map(fn {_employee_id, employee_slips} ->
        slip = List.first(employee_slips)
        final = Enum.find(employee_slips, & &1.tax_final_period)

        [
          slip.employee.employee_code,
          slip.employee.name,
          department_name(slip.employee),
          tahun,
          slip.tax_ptkp_status && Payroll.Tax.ptkp_label(slip.tax_ptkp_status),
          length(employee_slips),
          Enum.sum(Enum.map(employee_slips, &(&1.tax_gross_amount || 0))),
          final && final.tax_position_cost,
          final && final.tax_employee_contributions,
          final && final.tax_zakat,
          final && final.tax_ptkp_amount,
          final && final.tax_pkp,
          final && final.tax_annual_pph21,
          # Total dipotong termasuk saldo awal masa sebelumnya
          # (snapshot masa terakhir), supaya selisih vs setahun
          # nol bila tidak ada override.
          if(final,
            do: final.tax_previously_withheld + final.pph21_amount,
            else: Enum.sum(Enum.map(employee_slips, & &1.pph21_amount))
          ),
          if(final,
            do:
              final.tax_annual_pph21 -
                (final.tax_previously_withheld + final.pph21_amount)
          )
        ]
      end)
      |> Enum.sort_by(&Enum.at(&1, 1))

    %Dataset{
      key: "pph21_tahunan",
      sheet_name: "Rekap Tahunan",
      columns:
        Dataset.columns([
          {"Kode Karyawan", :text, 14},
          {"Nama", :text, 26},
          {"Departemen", :text, 20},
          {"Tahun Pajak", :integer, 12},
          {"Status PTKP", :text, 12},
          {"Jumlah Masa Terbit", :integer, 18},
          {"Bruto Pajak Setahun (slip terbit)", :money, 30},
          {"Biaya Jabatan", :money, 15},
          {"Iuran JHT/JP Karyawan", :money, 21},
          {"Zakat", :money, 14},
          {"PTKP", :money, 15},
          {"PKP", :money, 15},
          {"PPh 21 Setahun", :money, 16},
          {"Total Dipotong (bersih pengembalian)", :money, 34},
          {"Selisih vs Setahun", :money, 19}
        ]),
      rows: rows,
      total_row: pph21_total_row(rows, [6, 12, 13])
    }
  end

  defp filter_employee_department_annual(query, nil), do: query

  defp filter_employee_department_annual(query, department_id),
    do: where(query, [_p, _r, e], e.department_id == ^department_id)

  defp pph21_total_row([], _numeric_indexes), do: nil

  defp pph21_total_row(rows, numeric_indexes) do
    width = rows |> List.first() |> length()

    Enum.map(0..(width - 1), fn
      1 ->
        "TOTAL"

      index ->
        if index in numeric_indexes do
          Enum.sum(Enum.map(rows, &(Enum.at(&1, index) || 0)))
        end
    end)
  end

  defp filter_employee_department(query, nil), do: query

  defp filter_employee_department(query, department_id),
    do: where(query, [_p, e], e.department_id == ^department_id)

  defp payroll_row(%Payslip{} = slip, adjustments) do
    [
      slip.employee.employee_code,
      slip.employee.name,
      department_name(slip.employee),
      Employee.status_label(slip.employee_status),
      slip.attendance_days,
      slip.basic_salary,
      slip.allowance,
      slip.daily_wage_amount,
      slip.meal_amount,
      slip.transport_amount,
      slip.overtime_minutes,
      slip.overtime_amount,
      slip.gross_amount,
      slip.bpjs_wage_base,
      slip.bpjs_kesehatan_employee,
      slip.bpjs_kesehatan_employer,
      slip.bpjs_jht_employee,
      slip.bpjs_jht_employer,
      slip.bpjs_jp_employee,
      slip.bpjs_jp_employer,
      slip.bpjs_jkk_employer,
      slip.bpjs_jkm_employer,
      slip.bpjs_employee_total,
      slip.bpjs_employer_total,
      slip.pph21_amount,
      slip.net_amount,
      slip.adjustment_add_total,
      slip.adjustment_deduct_total,
      Enum.map_join(adjustments, "; ", fn adjustment ->
        "#{adjustment.label} (#{Hris.Payroll.Adjustment.kind_label(adjustment.kind)}) " <>
          "#{adjustment.amount}"
      end),
      yes_no(slip.incomplete),
      Enum.join(slip.warnings || [], "; ")
    ]
  end

  # Baris TOTAL: jumlah kolom numerik dari baris yang ter-export
  # (sesudah filter departemen) supaya selalu cocok dengan isi file.
  defp user_email(nil), do: nil

  defp user_email(user_id) do
    case Repo.get(Hris.Accounts.User, user_id) do
      %Hris.Accounts.User{email: email} -> email
      nil -> nil
    end
  end

  defp payroll_total_row([]), do: nil

  defp payroll_total_row(rows) do
    numeric_indexes = [
      4,
      5,
      6,
      7,
      8,
      9,
      10,
      11,
      12,
      13,
      14,
      15,
      16,
      17,
      18,
      19,
      20,
      21,
      22,
      23,
      24,
      25,
      26,
      27
    ]

    Enum.map(0..30, fn
      1 ->
        "TOTAL"

      index ->
        if index in numeric_indexes do
          rows |> Enum.map(&Enum.at(&1, index)) |> Enum.sum()
        end
    end)
  end

  defp build_karyawan(params) do
    with {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, status} <-
           parse_choice(params["status"], ~w(tetap kontrak harian), "Status karyawan"),
         {:ok, active} <- parse_active(params["active"]) do
      employees =
        Employees.list_employees(
          search: params["search"],
          status: status,
          department_id: department_id,
          active: active
        )

      dataset = %Dataset{
        key: "karyawan",
        sheet_name: "Karyawan",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Status Karyawan", :text, 15},
            {"Tanggal Masuk", :date, 14},
            {"Probation Sampai", :date, 16},
            {"Kontrak Sampai", :date, 15},
            {"Atasan Langsung", :text, 24},
            {"Aktif", :text, 9}
          ]),
        rows:
          Enum.map(employees, fn employee ->
            [
              employee.employee_code,
              employee.name,
              department_name(employee),
              employee.position && employee.position.name,
              Employee.status_label(employee.status),
              employee.hire_date,
              employee.probation_until,
              employee.contract_until,
              employee.supervisor && employee.supervisor.name,
              yes_no(employee.active)
            ]
          end)
      }

      {:ok,
       %{
         datasets: [dataset],
         filters:
           compact_filters(%{
             "department_id" => department_id,
             "status" => status,
             "active" => active,
             "search" => present(params["search"])
           }),
         file_filter: nil,
         filter_summary: "Data karyawan",
         note: nil
       }}
    end
  end

  defp build_harian21(params) do
    with {:ok, month} <- parse_month(params["month"]),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      [year, month_number] = month |> String.split("-") |> Enum.map(&String.to_integer/1)
      reference = Date.new!(year, month_number, 1)

      rows =
        reference
        |> Overtime.daily_monitoring()
        |> Enum.filter(fn %{employee: employee} ->
          is_nil(department_id) or employee.department_id == department_id
        end)
        |> Enum.map(fn row ->
          [
            row.employee.employee_code,
            row.employee.name,
            department_name(row.employee),
            month,
            row.current_days,
            row.previous_days,
            row.two_months_ago_days,
            Overtime.monitoring_level_label(row.level)
          ]
        end)

      dataset = %Dataset{
        key: "harian21",
        sheet_name: "Harian 21",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen", :text, 20},
            {"Bulan Acuan", :text, 12},
            {"Hari Hadir Bulan Ini", :integer, 20},
            {"Hari Hadir Bulan Lalu", :integer, 21},
            {"Hari Hadir 2 Bulan Lalu", :integer, 23},
            {"Status Peringatan", :text, 26}
          ]),
        rows: rows
      }

      {:ok,
       %{
         datasets: [dataset],
         filters: compact_filters(%{"month" => month, "department_id" => department_id}),
         file_filter: month,
         filter_summary: "Bulan acuan #{month}",
         note: "Hitungan memakai status Harian saat ini (status tidak punya riwayat perubahan)."
       }}
    end
  end

  defp build_rekrutmen(params) do
    today = Attendance.jakarta_today()
    default_from = Date.add(today, -89)

    with {:ok, date_from} <- parse_date(params["date_from"], default_from, "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], today, "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, job_opening_id} <- parse_department(params["job_opening_id"]),
         {:ok, stage} <-
           parse_choice(params["stage"], Recruitment.stages(), "Tahap lamaran"),
         {:ok, source} <-
           parse_choice(params["source"], Recruitment.sources(), "Sumber lamaran") do
      applications =
        Recruitment.report_applications(
          date_from: date_from,
          date_to: date_to,
          department_id: department_id,
          job_opening_id: job_opening_id,
          stage: stage,
          source: source
        )

      dataset = %Dataset{
        key: "rekrutmen",
        sheet_name: "Rekrutmen",
        columns:
          Dataset.columns([
            {"Lowongan", :text, 28},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Status Dicari", :text, 14},
            {"Nama Pelamar", :text, 26},
            {"Sumber", :text, 18},
            {"Tanggal Lamar", :date, 14},
            {"Tahap", :text, 14},
            {"Tgl Screening", :date, 14},
            {"Tgl Interview", :date, 14},
            {"Tgl Tes", :date, 12},
            {"Tgl Offer", :date, 12},
            {"Tgl Hasil Akhir", :date, 14},
            {"Skor Tes Terakhir", :integer, 16},
            {"Interview Terakhir", :date, 16},
            {"Status Offer", :text, 14},
            {"Hasil Akhir", :text, 22},
            {"Kode Karyawan", :text, 14},
            {"Kategori Alasan Tolak", :text, 24},
            {"Lama Proses (hari)", :integer, 18}
          ]),
        pdf_columns: [0, 4, 5, 6, 7, 13, 15, 16, 19],
        rows: Enum.map(applications, &rekrutmen_row/1)
      }

      {:ok,
       %{
         datasets: [dataset],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "department_id" => department_id,
             "job_opening_id" => job_opening_id,
             "stage" => stage,
             "source" => source
           }),
         file_filter: "#{Date.to_iso8601(date_from)}_#{Date.to_iso8601(date_to)}",
         filter_summary: "Lamaran #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note: "Tanpa email/telepon pelamar, tanpa nominal offer, tanpa catatan interview."
       }}
    end
  end

  defp rekrutmen_row(application) do
    opening = application.job_opening
    stage_dates = stage_dates(application)
    last_test = application.tests |> Enum.sort_by(& &1.id) |> List.last()

    last_interview =
      application.interviews |> Enum.sort_by(& &1.scheduled_at, DateTime) |> List.last()

    last_offer = application.offers |> Enum.sort_by(& &1.id) |> List.last()

    hasil_akhir =
      cond do
        application.converted_employee -> "Diterima (konversi)"
        application.stage == "diterima" -> "Diterima"
        application.stage == "ditolak" -> "Ditolak"
        true -> "Dalam proses"
      end

    end_date = stage_dates["diterima"] || stage_dates["ditolak"]
    applied_date = application.inserted_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()

    lama_proses =
      if end_date, do: Date.diff(end_date, applied_date), else: nil

    [
      opening.title,
      opening.department && opening.department.name,
      opening.position && opening.position.name,
      Employee.status_label(opening.employment_status),
      application.applicant.name,
      Recruitment.source_label(application.source),
      applied_date,
      Recruitment.stage_label(application.stage),
      stage_dates["screening"],
      stage_dates["interview"],
      stage_dates["tes"],
      stage_dates["offer"],
      end_date,
      last_test && last_test.score,
      last_interview &&
        last_interview.scheduled_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date(),
      last_offer && Recruitment.JobOffer.status_label(last_offer.status),
      hasil_akhir,
      application.converted_employee && application.converted_employee.employee_code,
      application.rejection_category &&
        Recruitment.rejection_category_label(application.rejection_category),
      lama_proses
    ]
  end

  defp stage_dates(application) do
    application.stage_history
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(%{}, fn history, acc ->
      date = history.inserted_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
      Map.put_new(acc, history.to_stage, date)
    end)
  end

  # Laporan appraisal (Sprint 15 §11.2): hasil per peserta +
  # distribusi kategori x departemen + ringkasan progres (PDF).
  # Tanpa komentar diri/atasan, alasan kalibrasi, dan tanggapan.
  defp build_appraisal(params) do
    with {:ok, cycle} <- parse_appraisal_cycle(params["cycle_id"]),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, status} <-
           parse_choice(params["status"], ~w(tetap kontrak harian), "Status karyawan"),
         {:ok, category} <-
           parse_choice(params["category"], Appraisal.categories(), "Kategori hasil") do
      filters = %{
        "department_id" => department_id,
        "status" => status,
        "category" => category
      }

      participants = Appraisal.report_rows(cycle.id, filters)
      progress = Appraisal.progress(cycle)

      hasil = %Dataset{
        key: "appraisal",
        sheet_name: "Hasil per Peserta",
        columns:
          Dataset.columns([
            {"Siklus", :text, 24},
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Departemen (snapshot)", :text, 20},
            {"Jabatan (snapshot)", :text, 20},
            {"Status (snapshot)", :text, 14},
            {"Penilai", :text, 24},
            {"Tahap", :text, 18},
            {"Nilai Aspek", :decimal, 12},
            {"Nilai Goals", :decimal, 12},
            {"Nilai Terhitung", :decimal, 14},
            {"Nilai Resmi", :decimal, 12},
            {"Kategori", :text, 20},
            {"Dikalibrasi", :text, 12},
            {"Tanpa Goals", :text, 12},
            {"Rekomendasi", :text, 22}
          ]),
        rows: Enum.map(participants, &appraisal_row(&1, cycle))
      }

      distribusi = %Dataset{
        key: "appraisal_distribusi",
        sheet_name: "Distribusi Kategori",
        columns:
          Dataset.columns([
            {"Departemen (snapshot)", :text, 24},
            {"Kategori", :text, 22},
            {"Jumlah Peserta", :integer, 16}
          ]),
        rows:
          Enum.map(Appraisal.distribution(cycle.id), fn row ->
            [row.department, row.category, row.count]
          end)
      }

      ringkasan = %Dataset{
        key: "appraisal_ringkasan",
        sheet_name: "Ringkasan Progres",
        columns:
          Dataset.columns([
            {"Progres", :text, 32},
            {"Jumlah", :integer, 14}
          ]),
        rows: [
          ["Total peserta", progress.total],
          ["Goals disetujui/tanpa goals", progress.goals_approved],
          ["Penilaian diri terkirim/dilewati", progress.self_done],
          ["Penilaian atasan terkirim", progress.supervisor_done],
          ["Hasil diterbitkan", progress.published],
          ["Tidak dinilai", progress.not_rated],
          ["Lewat batas tahap", progress.overdue]
        ]
      }

      {:ok,
       %{
         datasets: [hasil, distribusi, ringkasan],
         filters:
           compact_filters(%{
             "cycle_id" => cycle.id,
             "department_id" => department_id,
             "status" => status,
             "category" => category
           }),
         file_filter: "siklus-#{cycle.year}",
         filter_summary: "Siklus #{cycle.name} (#{cycle.year})",
         note:
           "Tanpa komentar diri/atasan, alasan kalibrasi, dan tanggapan karyawan. PDF hanya distribusi + ringkasan progres."
       }}
    end
  end

  defp appraisal_row(participant, cycle) do
    [
      cycle.name,
      participant.employee.employee_code,
      participant.employee.name,
      participant.department_name_snapshot,
      participant.position_name_snapshot,
      Employee.status_label(participant.employee_status_snapshot),
      (participant.rater_employee && participant.rater_employee.name) ||
        "HR (tanpa atasan)",
      Appraisal.Participant.stage_label(participant.stage),
      decimal_value(participant.aspect_score),
      decimal_value(participant.goals_score),
      decimal_value(participant.computed_score),
      decimal_value(participant.official_score),
      participant.category,
      yes_no(participant.calibrated),
      yes_no(participant.without_goals),
      participant.recommendation_category &&
        Appraisal.recommendation_label(participant.recommendation_category)
    ]
  end

  defp decimal_value(nil), do: nil
  defp decimal_value(%Decimal{} = value), do: Decimal.to_float(value)

  defp parse_appraisal_cycle(nil), do: {:error, "Siklus appraisal wajib dipilih."}
  defp parse_appraisal_cycle(""), do: {:error, "Siklus appraisal wajib dipilih."}

  defp parse_appraisal_cycle(value) do
    with {id, ""} <- Integer.parse(to_string(value)),
         %Appraisal.Cycle{} = cycle <- Repo.get(Appraisal.Cycle, id) do
      {:ok, cycle}
    else
      _ -> {:error, "Siklus appraisal tidak ditemukan."}
    end
  end

  # Laporan pelatihan (Sprint 16 §11.2): sesi + peserta + kepatuhan
  # pelatihan wajib. Permission reports.export + training.view.
  # Tanpa kontak pribadi, tanpa alasan pembatalan. Biaya kosong
  # tidak dianggap nol (dinyatakan di catatan). Kepatuhan adalah
  # keadaan hari ini, tidak terikat rentang tanggal sesi.
  defp build_pelatihan(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <-
           parse_date(params["date_from"], Date.add(today, -180), "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], Date.add(today, 180), "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, catalog_id} <- parse_catalog(params["catalog_id"]),
         {:ok, category} <-
           parse_choice(params["category"], Training.Catalog.categories(), "Kategori pelatihan"),
         {:ok, department_id} <- parse_department(params["department_id"]),
         {:ok, session_status} <-
           parse_choice(params["session_status"], Training.Session.statuses(), "Status sesi"),
         {:ok, participant_status} <-
           parse_choice(
             params["participant_status"],
             Training.Participant.statuses(),
             "Status peserta"
           ) do
      filters = %{
        date_from: date_from,
        date_to: date_to,
        catalog_id: catalog_id,
        category: category,
        department_id: department_id,
        session_status: session_status,
        participant_status: participant_status
      }

      session_rows = Training.report_sessions(filters)
      participants = Training.report_participants(filters)
      compliance = training_compliance_rows(filters, today)

      sesi = %Dataset{
        key: "pelatihan_sesi",
        sheet_name: "Sesi",
        columns:
          Dataset.columns([
            {"Katalog", :text, 28},
            {"Kategori", :text, 18},
            {"Penyelenggara", :text, 22},
            {"Mulai (WIB)", :datetime, 17},
            {"Selesai (WIB)", :datetime, 17},
            {"Tempat/Media", :text, 26},
            {"Pemateri", :text, 24},
            {"Kapasitas", :integer, 11},
            {"Terdaftar", :integer, 11},
            {"Daftar Tunggu", :integer, 13},
            {"Hadir", :integer, 9},
            {"Selesai", :integer, 9},
            {"Belum Dicatat", :integer, 13},
            {"Status Sesi", :text, 13},
            {"Biaya per Peserta", :money, 17},
            {"Total Biaya", :money, 15}
          ]),
        rows: Enum.map(session_rows, &training_session_row/1)
      }

      peserta = %Dataset{
        key: "pelatihan_peserta",
        sheet_name: "Peserta",
        columns:
          Dataset.columns([
            {"Sesi (Mulai WIB)", :datetime, 17},
            {"Katalog", :text, 28},
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Status Karyawan", :text, 15},
            {"Status Peserta", :text, 16},
            {"Kehadiran", :text, 14},
            {"Nilai", :integer, 9},
            {"Penyelesaian", :text, 15},
            {"Sertifikat Terarsip", :text, 18},
            {"Kedaluwarsa Sertifikat", :date, 20}
          ]),
        rows: Enum.map(participants, &training_participant_row/1)
      }

      kepatuhan = %Dataset{
        key: "pelatihan_kepatuhan",
        sheet_name: "Kepatuhan Wajib",
        columns:
          Dataset.columns([
            {"Katalog Wajib", :text, 28},
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Kepatuhan", :text, 20},
            {"Penyelesaian Terakhir", :date, 20},
            {"Kedaluwarsa Sertifikat", :date, 20}
          ]),
        rows: Enum.map(compliance.rows, &training_compliance_row/1)
      }

      kepatuhan_ringkasan = %Dataset{
        key: "pelatihan_kepatuhan_ringkasan",
        sheet_name: "Ringkasan Kepatuhan",
        columns:
          Dataset.columns([
            {"Katalog Wajib", :text, 32},
            {"Cakupan", :integer, 11},
            {"Patuh", :integer, 11},
            {"Segera Kedaluwarsa", :integer, 19},
            {"Belum Patuh", :integer, 13}
          ]),
        rows:
          Enum.map(compliance.summary, fn entry ->
            [
              entry.catalog.title,
              entry.scope_count,
              entry.compliant_count,
              entry.expiring_soon_count,
              entry.non_compliant_count
            ]
          end)
      }

      empty_cost_sessions =
        Enum.count(session_rows, &is_nil(&1.session.total_cost))

      total_cost =
        session_rows
        |> Enum.map(& &1.session.total_cost)
        |> Enum.reject(&is_nil/1)
        |> Enum.sum()

      {:ok,
       %{
         datasets: [sesi, peserta, kepatuhan, kepatuhan_ringkasan],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "catalog_id" => catalog_id,
             "category" => category,
             "department_id" => department_id,
             "session_status" => session_status,
             "participant_status" => participant_status
           }),
         file_filter: nil,
         filter_summary: "Sesi #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "Total biaya tercatat #{Training.format_rupiah(total_cost)}; " <>
             "#{empty_cost_sessions} sesi biayanya kosong dan tidak dihitung sebagai nol. " <>
             "Kepatuhan adalah keadaan hari ini. PDF hanya sesi + ringkasan kepatuhan; " <>
             "rincian peserta hanya CSV/XLSX. Tanpa kontak pribadi dan alasan pembatalan."
       }}
    end
  end

  defp training_session_row(%{session: session, counts: counts}) do
    catalog = session.catalog

    trainer =
      [session.trainer_employee && session.trainer_employee.name, session.trainer_name]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

    [
      catalog.title,
      Training.Catalog.category_label(catalog.category),
      Training.Catalog.provider_label(catalog),
      jakarta(session.starts_at),
      jakarta(session.ends_at),
      session.location,
      present(trainer),
      session.capacity,
      counts.seat,
      counts.waitlist,
      counts.hadir,
      counts.selesai,
      counts.belum_dicatat,
      Training.Session.status_label(session.status),
      session.cost_per_participant,
      session.total_cost
    ]
  end

  defp training_participant_row(participant) do
    employee = participant.employee
    document = Training.current_certificate_document(participant)

    [
      jakarta(participant.session.starts_at),
      participant.session.catalog.title,
      employee.name,
      employee.employee_code,
      department_name(employee),
      employee.position && employee.position.name,
      Employee.status_label(employee.status),
      Training.Participant.status_label(participant.status),
      Training.Participant.attendance_label(participant.attendance),
      participant.score,
      training_completion_label(participant),
      yes_no(not is_nil(document)),
      document && document.expires_on
    ]
  end

  # Peserta tidak hadir terbaca tidak selesai di laporan (§6.2).
  defp training_completion_label(%{completion: completion}) when not is_nil(completion),
    do: Training.Participant.completion_label(completion)

  defp training_completion_label(%{attendance: "tidak_hadir"}), do: "Tidak selesai"
  defp training_completion_label(_participant), do: "Belum dicatat"

  defp training_compliance_rows(filters, today) do
    entries =
      today
      |> Training.compliance()
      |> Enum.filter(fn entry ->
        (is_nil(filters.catalog_id) or entry.catalog.id == filters.catalog_id) and
          (is_nil(filters.category) or entry.catalog.category == filters.category)
      end)

    rows =
      Enum.flat_map(entries, fn entry ->
        entry.rows
        |> Enum.filter(fn row ->
          is_nil(filters.department_id) or row.employee.department_id == filters.department_id
        end)
        |> Enum.map(&Map.put(&1, :catalog, entry.catalog))
      end)

    %{summary: entries, rows: rows}
  end

  defp training_compliance_row(row) do
    employee = row.employee

    [
      row.catalog.title,
      employee.name,
      employee.employee_code,
      department_name(employee),
      employee.position && employee.position.name,
      Training.compliance_status_label(row.status),
      row.last_completion,
      row.certificate_expires_on
    ]
  end

  # Laporan onboarding (Sprint 17 §9): daftar per onboarding +
  # tugas per onboarding terfilter. Permission reports.export +
  # onboarding.view. Tanpa catatan tugas/alasan lewati/batal.
  # Keadaan tugas otomatis dihitung dari data nyata hari ini.
  defp build_onboarding(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <-
           parse_date(params["date_from"], Date.add(today, -180), "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], Date.add(today, 180), "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, status} <-
           parse_choice(
             params["status"],
             Onboarding.EmployeeOnboarding.statuses(),
             "Status onboarding"
           ),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      filters = %{
        date_from: date_from,
        date_to: date_to,
        status: status,
        department_id: department_id
      }

      entries = Onboarding.report_entries(filters, today)

      daftar = %Dataset{
        key: "onboarding",
        sheet_name: "Onboarding",
        columns:
          Dataset.columns([
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Status Karyawan", :text, 15},
            {"Tanggal Mulai", :date, 14},
            {"Status Onboarding", :text, 16},
            {"Sumber", :text, 18},
            {"Progres %", :integer, 10},
            {"Tugas Selesai", :integer, 13},
            {"Total Tugas", :integer, 11},
            {"Lewat Tenggat", :integer, 13},
            {"Selesai Pada", :datetime, 17}
          ]),
        rows: Enum.map(entries, &onboarding_row/1)
      }

      tugas = %Dataset{
        key: "onboarding_tugas",
        sheet_name: "Tugas",
        columns:
          Dataset.columns([
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Tugas", :text, 42},
            {"Penanggung Jawab", :text, 18},
            {"Jenis", :text, 30},
            {"Tenggat", :date, 12},
            {"Status Tugas", :text, 14},
            {"Lewat Tenggat", :text, 13}
          ]),
        rows:
          Enum.flat_map(entries, fn entry ->
            Enum.map(entry.tasks, &onboarding_task_row(entry, &1))
          end)
      }

      {:ok,
       %{
         datasets: [daftar, tugas],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "status" => status,
             "department_id" => department_id
           }),
         file_filter: nil,
         filter_summary: "Mulai #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "Keadaan tugas otomatis dihitung dari data nyata hari ini. " <>
             "PDF hanya daftar onboarding; rincian tugas hanya CSV/XLSX. " <>
             "Tanpa catatan tugas dan alasan lewati/batal."
       }}
    end
  end

  defp onboarding_row(entry) do
    onboarding = entry.onboarding
    employee = onboarding.employee

    [
      onboarding.snapshot_name,
      employee && employee.employee_code,
      onboarding.snapshot_department,
      onboarding.snapshot_position,
      employee && Employee.status_label(employee.status),
      onboarding.start_on,
      Onboarding.EmployeeOnboarding.status_label(onboarding.status),
      Onboarding.EmployeeOnboarding.source_label(onboarding.source),
      entry.progress_percent,
      entry.done,
      entry.total,
      entry.overdue_count,
      jakarta(onboarding.completed_at)
    ]
  end

  defp onboarding_task_row(entry, task_entry) do
    onboarding = entry.onboarding
    task = task_entry.task

    [
      onboarding.snapshot_name,
      onboarding.employee && onboarding.employee.employee_code,
      task.title,
      Onboarding.Task.assignee_label_text(task),
      Onboarding.TemplateTask.kind_label(task.kind),
      task.due_on,
      Onboarding.Task.status_label(task_entry.status),
      yes_no(task_entry.overdue)
    ]
  end

  # Laporan offboarding (Sprint 18 §10.4): daftar per offboarding
  # + tugas terfilter. Permission reports.export +
  # offboarding.view. Jenis keluar sebagai kategori turnover;
  # tanpa rincian alasan, catatan tugas/exit interview, alasan
  # lewati/batal, snapshot sisa cuti, nominal apa pun. Keadaan
  # tugas otomatis dihitung dari data nyata hari ini.
  defp build_offboarding(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <-
           parse_date(params["date_from"], Date.add(today, -180), "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], Date.add(today, 180), "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, status} <-
           parse_choice(
             params["status"],
             Offboarding.EmployeeOffboarding.statuses(),
             "Status offboarding"
           ),
         {:ok, exit_type} <-
           parse_choice(
             params["exit_type"],
             Offboarding.EmployeeOffboarding.exit_types(),
             "Jenis keluar"
           ),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      filters = %{
        date_from: date_from,
        date_to: date_to,
        status: status,
        exit_type: exit_type,
        department_id: department_id
      }

      entries = Offboarding.report_entries(filters, today)

      daftar = %Dataset{
        key: "offboarding",
        sheet_name: "Offboarding",
        columns:
          Dataset.columns([
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Departemen", :text, 20},
            {"Jabatan", :text, 20},
            {"Status Karyawan", :text, 15},
            {"Tanggal Masuk", :date, 14},
            {"Tanggal Pemberitahuan", :date, 18},
            {"Hari Terakhir", :date, 14},
            {"Jenis Keluar", :text, 24},
            {"Status Offboarding", :text, 18},
            {"Progres %", :integer, 10},
            {"Tugas Selesai", :integer, 13},
            {"Total Tugas", :integer, 11},
            {"Lewat Tenggat", :integer, 13},
            {"Selesai Pada", :datetime, 17}
          ]),
        rows: Enum.map(entries, &offboarding_row/1)
      }

      tugas = %Dataset{
        key: "offboarding_tugas",
        sheet_name: "Tugas",
        columns:
          Dataset.columns([
            {"Nama", :text, 26},
            {"Kode Karyawan", :text, 14},
            {"Tugas", :text, 42},
            {"Penanggung Jawab", :text, 18},
            {"Jenis", :text, 34},
            {"Tenggat", :date, 12},
            {"Status Tugas", :text, 14},
            {"Lewat Tenggat", :text, 13}
          ]),
        rows:
          Enum.flat_map(entries, fn entry ->
            Enum.map(entry.tasks, &offboarding_task_row(entry, &1))
          end)
      }

      {:ok,
       %{
         datasets: [daftar, tugas],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "status" => status,
             "exit_type" => exit_type,
             "department_id" => department_id
           }),
         file_filter: nil,
         filter_summary:
           "Hari terakhir #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "Keadaan tugas otomatis dihitung dari data nyata hari ini. " <>
             "PDF hanya daftar offboarding; rincian tugas hanya CSV/XLSX. " <>
             "Tanpa rincian alasan keluar, catatan tugas/exit interview, " <>
             "alasan lewati/batal, dan snapshot sisa cuti."
       }}
    end
  end

  defp offboarding_row(entry) do
    offboarding = entry.offboarding

    [
      offboarding.snapshot_name,
      offboarding.snapshot_code,
      offboarding.snapshot_department,
      offboarding.snapshot_position,
      offboarding.snapshot_status && Employee.status_label(offboarding.snapshot_status),
      offboarding.snapshot_hire_date,
      offboarding.notice_on,
      offboarding.effective_on,
      Offboarding.EmployeeOffboarding.exit_type_label(offboarding.exit_type),
      Offboarding.EmployeeOffboarding.status_label(offboarding.status),
      entry.progress_percent,
      entry.done,
      entry.total,
      entry.overdue_count,
      jakarta(offboarding.completed_at)
    ]
  end

  defp offboarding_task_row(entry, task_entry) do
    offboarding = entry.offboarding
    task = task_entry.task

    [
      offboarding.snapshot_name,
      offboarding.snapshot_code,
      task.title,
      Offboarding.Task.assignee_label_text(task),
      Offboarding.TemplateTask.kind_label(task.kind),
      task.due_on,
      Offboarding.Task.status_label(task_entry.status),
      yes_no(task_entry.overdue)
    ]
  end

  # Laporan tukar shift (Sprint 20 §12): satu baris per pengajuan
  # + distribusi status per departemen (PDF ringkas). Permission
  # reports.export + shift_swaps.view, audit unduhan sebelum
  # berkas dikirim, tanpa alasan tukar/penolakan/pembatalan.
  defp build_tukar_shift(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <-
           parse_date(params["date_from"], Date.add(today, -90), "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], Date.add(today, 90), "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, status} <-
           parse_choice(params["status"], ShiftSwaps.Request.statuses(), "Status tukar shift"),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      requests =
        ShiftSwaps.report_entries(%{
          status: status,
          department_id: department_id,
          date_from: date_from,
          date_to: date_to
        })

      daftar = %Dataset{
        key: "tukar_shift",
        sheet_name: "Tukar Shift",
        columns:
          Dataset.columns([
            {"ID", :integer, 8},
            {"Pengaju", :text, 24},
            {"Departemen Pengaju", :text, 20},
            {"Rekan", :text, 24},
            {"Departemen Rekan", :text, 20},
            {"Bentuk", :text, 26},
            {"Cara", :text, 16},
            {"Tanggal Pengaju", :date, 15},
            {"Tanggal Rekan", :date, 15},
            {"Shift Asal Pengaju", :text, 18},
            {"Shift Asal Rekan", :text, 18},
            {"Shift Hasil Pengaju", :text, 18},
            {"Shift Hasil Rekan", :text, 18},
            {"Status", :text, 18},
            {"Penilai", :text, 30},
            {"Keputusan Pada", :datetime, 17},
            {"Diajukan Pada", :datetime, 17}
          ]),
        rows: Enum.map(requests, &tukar_shift_row/1)
      }

      distribusi = %Dataset{
        key: "tukar_shift_distribusi",
        sheet_name: "Distribusi",
        columns:
          Dataset.columns([
            {"Departemen", :text, 24},
            {"Status", :text, 20},
            {"Jumlah", :integer, 12}
          ]),
        rows: tukar_shift_distribution(requests)
      }

      {:ok,
       %{
         datasets: [daftar, distribusi],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "status" => status,
             "department_id" => department_id
           }),
         file_filter: nil,
         filter_summary:
           "Tanggal pengaju #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "PDF hanya distribusi status per departemen; daftar per pengajuan hanya CSV/XLSX. " <>
             "Tanpa alasan tukar, alasan penolakan, dan alasan pembatalan."
       }}
    end
  end

  defp tukar_shift_row(request) do
    {result_requester, result_counterpart} =
      case request.kind do
        "shift" ->
          {request.counterpart_shift && request.counterpart_shift.name,
           request.requester_shift && request.requester_shift.name}

        "hari" ->
          {request.counterpart_shift && request.counterpart_shift.name,
           request.requester_shift && request.requester_shift.name}

        _ ->
          {nil, nil}
      end

    [
      request.id,
      request.requester && request.requester.name,
      request.requester && request.requester.department &&
        request.requester.department.name,
      request.counterpart && request.counterpart.name,
      request.counterpart && request.counterpart.department &&
        request.counterpart.department.name,
      ShiftSwaps.Request.kind_label(request.kind),
      ShiftSwaps.Request.mode_label(request.mode),
      request.requester_date,
      request.counterpart_date,
      request.requester_shift && request.requester_shift.name,
      request.counterpart_shift && request.counterpart_shift.name,
      result_requester,
      result_counterpart,
      ShiftSwaps.Request.status_label(request.status),
      tukar_shift_approvers(request),
      jakarta(request.decided_at),
      jakarta(request.inserted_at)
    ]
  end

  defp tukar_shift_approvers(request) do
    request
    |> ShiftSwaps.Request.approver_slots()
    |> Enum.map(fn slot ->
      name =
        cond do
          slot.is_hr -> "HR"
          slot.slot == 1 and request.approver1_employee -> request.approver1_employee.name
          slot.slot == 2 and request.approver2_employee -> request.approver2_employee.name
          true -> "Atasan"
        end

      case slot.decision do
        nil -> name <> " (menunggu)"
        decision -> name <> " (" <> decision <> ")"
      end
    end)
    |> Enum.join("; ")
  end

  defp tukar_shift_distribution(requests) do
    requests
    |> Enum.group_by(fn request ->
      department =
        request.requester && request.requester.department &&
          request.requester.department.name

      {department || "Tanpa departemen", ShiftSwaps.Request.status_label(request.status)}
    end)
    |> Enum.map(fn {{department, status}, group} -> [department, status, length(group)] end)
    |> Enum.sort()
  end

  # Laporan K3 (Sprint 21 §11): daftar ringkas + CAPA + ringkasan
  # statistik (PDF). Permission reports.export + k3.view, audit
  # unduhan sebelum berkas dikirim. TANPA nama korban, bagian
  # tubuh, nama pelapor, nama saksi, uraian bebas laporan/
  # investigasi. Akar masalah kategori boleh.
  defp build_k3(params) do
    today = Attendance.jakarta_today()

    with {:ok, date_from} <-
           parse_date(params["date_from"], Date.add(today, -365), "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], today, "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, status} <-
           parse_choice(params["status"], Safety.Report.statuses(), "Status K3"),
         {:ok, kind} <- parse_choice(params["kind"], Safety.Report.kinds(), "Jenis K3"),
         {:ok, severity} <-
           parse_choice(params["severity"], Safety.Report.severities(), "Keparahan K3"),
         {:ok, department_id} <- parse_department(params["department_id"]) do
      entries =
        Safety.report_entries(%{
          status: status,
          kind: kind,
          severity: severity,
          department_id: department_id,
          date_from: date_from,
          date_to: date_to
        })

      daftar = %Dataset{
        key: "k3",
        sheet_name: "Laporan K3",
        columns:
          Dataset.columns([
            {"ID", :integer, 8},
            {"Jenis", :text, 24},
            {"Status", :text, 24},
            {"Keparahan", :text, 18},
            {"Departemen", :text, 20},
            {"Area", :text, 28},
            {"Waktu Kejadian", :datetime, 17},
            {"Dilaporkan Pada", :datetime, 17},
            {"Ada Korban", :text, 12},
            {"Akar Masalah", :text, 36},
            {"Akar Masalah Utama", :text, 24},
            {"Pelaporan Eksternal", :text, 28},
            {"Ditutup Pada", :datetime, 17}
          ]),
        rows: Enum.map(entries.reports, &k3_row(&1, entries.root_causes))
      }

      capa = %Dataset{
        key: "k3_capa",
        sheet_name: "CAPA",
        columns:
          Dataset.columns([
            {"ID Laporan", :integer, 12},
            {"Jenis Laporan", :text, 24},
            {"Departemen", :text, 20},
            {"Tindakan", :text, 44},
            {"Jenis Tindakan", :text, 16},
            {"Penanggung Jawab", :text, 24},
            {"Tenggat", :date, 14},
            {"Status", :text, 28},
            {"Lewat Tenggat", :text, 14}
          ]),
        rows: Enum.map(entries.capas, &k3_capa_row(&1, today))
      }

      statistik = %Dataset{
        key: "k3_statistik",
        sheet_name: "Statistik",
        columns:
          Dataset.columns([
            {"Indikator", :text, 52},
            {"Nilai", :text, 28}
          ]),
        rows: k3_statistik_rows(today)
      }

      {:ok,
       %{
         datasets: [daftar, capa, statistik],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "status" => status,
             "kind" => kind,
             "severity" => severity,
             "department_id" => department_id
           }),
         file_filter: nil,
         filter_summary: "Kejadian #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "PDF hanya ringkasan statistik; daftar + CAPA hanya CSV/XLSX. " <>
             "Tanpa nama korban, bagian tubuh, nama pelapor, nama saksi, dan uraian bebas. " <>
             "Hari tanpa kecelakaan berdasarkan laporan tercatat."
       }}
    end
  end

  defp k3_row(report, root_causes) do
    causes = Map.get(root_causes, report.id, %{causes: [], primary: nil})

    [
      report.id,
      Safety.Report.kind_label(report.kind),
      Safety.Report.status_label(report.status),
      Safety.Report.severity_label(report.severity),
      report.department && report.department.name,
      report.area,
      jakarta(report.occurred_at),
      jakarta(report.inserted_at),
      yes_no(report.has_victim),
      causes.causes
      |> Enum.map(&Safety.Investigation.root_cause_label/1)
      |> Enum.join("; "),
      causes.primary && Safety.Investigation.root_cause_label(causes.primary),
      Safety.Report.external_label(report.external_report_status),
      jakarta(report.closed_at)
    ]
  end

  defp k3_capa_row(capa, today) do
    [
      capa.report_id,
      capa.report && Safety.Report.kind_label(capa.report.kind),
      capa.report && capa.report.department && capa.report.department.name,
      capa.description,
      Safety.CorrectiveAction.kind_label(capa.kind),
      Safety.CorrectiveAction.assignee_name(capa),
      capa.due_on,
      Safety.CorrectiveAction.status_label(capa.status),
      yes_no(Safety.CorrectiveAction.overdue?(capa, today))
    ]
  end

  defp k3_statistik_rows(today) do
    stats = Safety.statistics(today)
    days = stats.days_without_injury

    [
      [
        "Hari tanpa kecelakaan cedera (berdasarkan laporan tercatat)",
        if(days.days, do: "#{days.days} hari", else: "Belum ada insiden cedera tercatat")
      ],
      ["Belum ditriase", stats.untriaged],
      ["CAPA lewat tenggat", stats.overdue_capa],
      ["Total hari kerja hilang (manual HR)", stats.total_lost_workdays],
      [
        "Rasio near-miss : insiden",
        "#{stats.near_miss_ratio.near_miss} : #{stats.near_miss_ratio.incidents}" <>
          if(stats.near_miss_ratio.ratio, do: " (#{stats.near_miss_ratio.ratio})", else: "")
      ],
      [
        "Rata-rata hari triase ke tutup",
        if(stats.avg_triage_to_close_days, do: stats.avg_triage_to_close_days, else: "-")
      ]
    ] ++
      Enum.map(Safety.Report.kinds(), fn kind ->
        ["Jumlah #{Safety.Report.kind_label(kind)}", Map.get(stats.by_kind, kind, 0)]
      end) ++
      Enum.map(stats.root_causes, fn row ->
        [
          "Akar masalah #{Safety.Investigation.root_cause_label(row.root_cause)}",
          row.count
        ]
      end)
  end

  defp parse_catalog(nil), do: {:ok, nil}
  defp parse_catalog(""), do: {:ok, nil}

  defp parse_catalog(value) do
    case Integer.parse(to_string(value)) do
      {id, ""} -> {:ok, id}
      _ -> {:error, "Katalog pelatihan tidak valid."}
    end
  end

  # Reimbursement per periode/kategori/karyawan (FR-24): rentang
  # tanggal pengeluaran, filter status/kategori. Tanpa keperluan
  # detail dan tanpa bukti di semua format; PDF ringkasan saja.
  defp build_reimbursement(params) do
    today = Attendance.jakarta_today()
    default_from = Date.beginning_of_month(today)

    with {:ok, date_from} <- parse_date(params["date_from"], default_from, "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], today, "Tanggal selesai"),
         :ok <- check_range(date_from, date_to),
         {:ok, status} <-
           parse_choice(
             params["status"],
             Hris.Reimbursements.Claim.statuses(),
             "Status klaim"
           ),
         {:ok, category_id} <- parse_category(params["category_id"]) do
      claims =
        Reimbursements.list_for_report(date_from, date_to,
          status: status,
          category_id: category_id
        )

      klaim = %Dataset{
        key: "reimbursement",
        sheet_name: "Klaim",
        columns:
          Dataset.columns([
            {"Tanggal Pengeluaran", :date, 16},
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Kategori", :text, 24},
            {"Status", :text, 20},
            {"Nominal Diajukan", :money, 16},
            {"Nominal Disetujui", :money, 16},
            {"Kena Pajak", :text, 11},
            {"Jalur Cair", :text, 16},
            {"Tanggal Cair", :date, 13},
            {"Diinput HR", :text, 11}
          ]),
        rows: Enum.map(claims, &reimbursement_row/1),
        total_row: reimbursement_total_row(claims)
      }

      per_kategori = %Dataset{
        key: "reimbursement_kategori",
        sheet_name: "Per Kategori",
        columns:
          Dataset.columns([
            {"Kategori", :text, 28},
            {"Jumlah Klaim", :integer, 13},
            {"Total Diajukan", :money, 16},
            {"Total Disetujui", :money, 16},
            {"Total Cair", :money, 16}
          ]),
        rows: reimbursement_summary_rows(claims, & &1.category_name)
      }

      per_karyawan = %Dataset{
        key: "reimbursement_karyawan",
        sheet_name: "Per Karyawan",
        columns:
          Dataset.columns([
            {"Karyawan", :text, 34},
            {"Jumlah Klaim", :integer, 13},
            {"Total Diajukan", :money, 16},
            {"Total Disetujui", :money, 16},
            {"Total Cair", :money, 16}
          ]),
        rows:
          reimbursement_summary_rows(
            claims,
            &"#{&1.employee.name} (#{&1.employee.employee_code})"
          )
      }

      {:ok,
       %{
         datasets: [klaim, per_kategori, per_karyawan],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to),
             "status" => status,
             "category_id" => category_id
           }),
         file_filter: "#{Date.to_iso8601(date_from)}_#{Date.to_iso8601(date_to)}",
         filter_summary:
           "Tanggal pengeluaran #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}",
         note:
           "Tanpa keperluan detail dan tanpa bukti struk. PDF ringkasan per kategori + per karyawan saja."
       }}
    end
  end

  defp reimbursement_row(claim) do
    [
      claim.expense_date,
      claim.employee.employee_code,
      claim.employee.name,
      claim.category_name,
      Hris.Reimbursements.Claim.status_label(claim.status),
      claim.amount,
      claim.approved_amount,
      yes_no(claim.taxable),
      if(claim.payout_method,
        do: Hris.Reimbursements.Claim.payout_method_label(claim.payout_method)
      ),
      claim.paid_on,
      yes_no(claim.input_by_hr)
    ]
  end

  defp reimbursement_total_row(claims) do
    [
      "TOTAL",
      nil,
      nil,
      nil,
      nil,
      Enum.sum(Enum.map(claims, & &1.amount)),
      claims |> Enum.map(&(&1.approved_amount || 0)) |> Enum.sum(),
      nil,
      nil,
      nil,
      nil
    ]
  end

  defp reimbursement_summary_rows(claims, key_fun) do
    claims
    |> Enum.group_by(key_fun)
    |> Enum.sort_by(fn {key, _group} -> key end)
    |> Enum.map(fn {key, group} ->
      [
        key,
        length(group),
        Enum.sum(Enum.map(group, & &1.amount)),
        group |> Enum.map(&(&1.approved_amount || 0)) |> Enum.sum(),
        group
        |> Enum.filter(&(&1.status == "cair"))
        |> Enum.map(&Hris.Reimbursements.Claim.payable_amount/1)
        |> Enum.sum()
      ]
    end)
  end

  defp parse_category(nil), do: {:ok, nil}
  defp parse_category(""), do: {:ok, nil}

  defp parse_category(value) do
    case Integer.parse(to_string(value)) do
      {id, ""} -> {:ok, id}
      _other -> {:error, "Kategori reimbursement tidak valid."}
    end
  end

  # Kasbon (FR-25): aktif + sisa keadaan kini, rekap potongan
  # cicilan terbit per periode rentang tanggal gajian, yang
  # menunggak jadwal. Tanpa alasan keperluan di semua format;
  # PDF aktif + sisa saja.
  defp build_kasbon(params) do
    today = Attendance.jakarta_today()
    default_from = Date.beginning_of_month(today)

    with {:ok, date_from} <- parse_date(params["date_from"], default_from, "Tanggal mulai"),
         {:ok, date_to} <- parse_date(params["date_to"], today, "Tanggal selesai"),
         :ok <- check_range(date_from, date_to) do
      data = Loans.report_data(date_from, date_to)

      aktif = %Dataset{
        key: "kasbon_aktif",
        sheet_name: "Aktif dan Sisa",
        columns:
          Dataset.columns([
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Status", :text, 22},
            {"Nominal Disetujui", :money, 17},
            {"Tenor (bulan)", :integer, 13},
            {"Mulai Potong", :date, 13},
            {"Tanggal Cair", :date, 13},
            {"Cicilan Terpotong", :integer, 16},
            {"Sisa Kasbon", :money, 16},
            {"Penyelesaian Keluar", :text, 30}
          ]),
        rows: Enum.map(data.active, &kasbon_loan_row/1),
        total_row: kasbon_loan_total_row(data.active)
      }

      potongan = %Dataset{
        key: "kasbon_potongan",
        sheet_name: "Potongan per Periode",
        columns:
          Dataset.columns([
            {"Periode Gajian", :date, 15},
            {"Kode Karyawan", :text, 14},
            {"Nama", :text, 26},
            {"Cicilan Ke", :integer, 11},
            {"Nominal Jadwal", :money, 16},
            {"Nominal Terpotong", :money, 17},
            {"Batas 50% Terpicu", :text, 17},
            {"Selisih Bergeser", :money, 16}
          ]),
        rows: Enum.map(data.deductions, &kasbon_deduction_row/1),
        total_row: kasbon_deduction_total_row(data.deductions)
      }

      menunggak = %Dataset{
        key: "kasbon_menunggak",
        sheet_name: "Menunggak Jadwal",
        columns: aktif.columns,
        rows: Enum.map(data.overdue, &kasbon_loan_row/1),
        total_row: kasbon_loan_total_row(data.overdue)
      }

      {:ok,
       %{
         datasets: [aktif, potongan, menunggak],
         filters:
           compact_filters(%{
             "date_from" => Date.to_iso8601(date_from),
             "date_to" => Date.to_iso8601(date_to)
           }),
         file_filter: "#{Date.to_iso8601(date_from)}_#{Date.to_iso8601(date_to)}",
         filter_summary:
           "Potongan periode gajian #{format_date_id(date_from)} s.d. #{format_date_id(date_to)}; aktif + sisa keadaan kini",
         note:
           "Tanpa alasan keperluan kasbon. PDF aktif + sisa saja. " <>
             "Batas 50% PP 36/2021 Pasal 65; definisi pembayaran upah [konfirmasi HR/ahli]."
       }}
    end
  end

  defp kasbon_loan_row(loan) do
    [
      loan.employee.employee_code,
      loan.employee.name,
      Hris.Loans.Loan.status_label(loan.status),
      Hris.Loans.Loan.final_amount(loan),
      Hris.Loans.Loan.final_tenor(loan),
      loan.start_period,
      loan.disbursed_on,
      loan.installments_paid_count,
      loan.outstanding_amount,
      if(loan.exit_settlement_choice,
        do: Hris.Loans.Loan.exit_choice_label(loan.exit_settlement_choice)
      )
    ]
  end

  defp kasbon_loan_total_row(loans) do
    [
      "TOTAL",
      nil,
      nil,
      Enum.sum(Enum.map(loans, &Hris.Loans.Loan.final_amount/1)),
      nil,
      nil,
      nil,
      nil,
      Enum.sum(Enum.map(loans, & &1.outstanding_amount)),
      nil
    ]
  end

  defp kasbon_deduction_row(repayment) do
    [
      repayment.period_payday,
      repayment.loan.employee.employee_code,
      repayment.loan.employee.name,
      repayment.installment_number,
      repayment.planned_amount,
      repayment.amount,
      yes_no(repayment.capped),
      repayment.cap_shortfall
    ]
  end

  defp kasbon_deduction_total_row(deductions) do
    [
      "TOTAL",
      nil,
      nil,
      nil,
      Enum.sum(Enum.map(deductions, &(&1.planned_amount || 0))),
      Enum.sum(Enum.map(deductions, & &1.amount)),
      nil,
      Enum.sum(Enum.map(deductions, & &1.cap_shortfall))
    ]
  end

  ## Parsing parameter (tidak valid = pesan Bahasa Indonesia, bukan 500)

  defp parse_date(nil, default, _label), do: {:ok, default}
  defp parse_date("", default, _label), do: {:ok, default}

  defp parse_date(value, _default, label) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      :error -> {:error, "#{label} tidak valid. Gunakan format tanggal yyyy-mm-dd."}
    end
  end

  defp parse_optional_date(nil, _label), do: {:ok, nil}
  defp parse_optional_date("", _label), do: {:ok, nil}

  defp parse_optional_date(value, label) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      :error -> {:error, "#{label} tidak valid. Gunakan format tanggal yyyy-mm-dd."}
    end
  end

  defp check_range(%Date{} = from, %Date{} = to) do
    cond do
      Date.compare(to, from) == :lt ->
        {:error, "Tanggal selesai tidak boleh sebelum tanggal mulai."}

      Date.diff(to, from) + 1 > @max_range_days ->
        {:error,
         "Rentang tanggal melebihi batas #{@max_range_days} hari. Persempit periode lalu coba lagi."}

      true ->
        :ok
    end
  end

  defp check_optional_range(nil, _to), do: :ok
  defp check_optional_range(_from, nil), do: :ok
  defp check_optional_range(from, to), do: check_range(from, to)

  defp parse_month(nil), do: {:ok, current_month()}
  defp parse_month(""), do: {:ok, current_month()}

  defp parse_month(value) do
    with [year, month] <- String.split(value, "-"),
         {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         true <- month in 1..12 and year in 2000..2100 do
      {:ok, "#{year}-#{String.pad_leading(Integer.to_string(month), 2, "0")}"}
    else
      _ -> {:error, "Bulan tidak valid. Gunakan format yyyy-mm."}
    end
  end

  defp current_month do
    today = Attendance.jakarta_today()
    "#{today.year}-#{String.pad_leading(Integer.to_string(today.month), 2, "0")}"
  end

  defp parse_department(nil), do: {:ok, nil}
  defp parse_department(""), do: {:ok, nil}

  defp parse_department(value) do
    case Integer.parse(to_string(value)) do
      {id, ""} -> {:ok, id}
      _ -> {:error, "Departemen tidak valid."}
    end
  end

  defp parse_choice(nil, _choices, _label), do: {:ok, nil}
  defp parse_choice("", _choices, _label), do: {:ok, nil}

  defp parse_choice(value, choices, label) do
    if value in choices, do: {:ok, value}, else: {:error, "#{label} tidak valid."}
  end

  defp parse_year(nil, default), do: {:ok, default}
  defp parse_year("", default), do: {:ok, default}

  defp parse_year(value, _default) do
    case Integer.parse(to_string(value)) do
      {year, ""} when year in 2000..2100 -> {:ok, year}
      _ -> {:error, "Tahun saldo tidak valid."}
    end
  end

  defp parse_active(nil), do: {:ok, nil}
  defp parse_active(""), do: {:ok, nil}
  defp parse_active("true"), do: {:ok, true}
  defp parse_active("false"), do: {:ok, false}
  defp parse_active(_value), do: {:error, "Filter aktif tidak valid."}

  defp parse_run(nil), do: {:error, "Run payroll wajib dipilih."}
  defp parse_run(""), do: {:error, "Run payroll wajib dipilih."}

  defp parse_run(value) do
    with {id, ""} <- Integer.parse(to_string(value)),
         %Run{} = run <- Repo.get(Run, id) do
      {:ok, run}
    else
      _ -> {:error, "Run payroll tidak ditemukan."}
    end
  end

  ## Pembantu

  defp jakarta(nil), do: nil
  defp jakarta(%DateTime{} = utc), do: Attendance.to_jakarta(utc)

  defp department_name(%Employee{department: %{name: name}}), do: name
  defp department_name(_employee), do: nil

  defp yes_no(true), do: "Ya"
  defp yes_no(false), do: "Tidak"

  defp present(nil), do: nil
  defp present(""), do: nil
  defp present(value), do: value

  defp compact_filters(filters) do
    Map.reject(filters, fn {_key, value} -> is_nil(value) end)
  end

  defp format_date_id(%Date{} = date) do
    "#{pad(date.day)}/#{pad(date.month)}/#{date.year}"
  end

  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")
end
