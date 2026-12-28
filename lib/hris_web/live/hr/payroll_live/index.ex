defmodule HrisWeb.Hr.PayrollLive.Index do
  @moduledoc """
  Daftar periode payroll + buat run baru (FR-07), izin payroll.view
  (atau payroll.approve untuk pemeriksa); buat run payroll.manage,
  konfigurasi salary_config.manage. Sprint 22 FR-20: panel tarif
  lembur (nilai berlaku + sumber + tautan kelola + pratinjau
  dampak periode berjalan), panel kelengkapan pajak diperluas
  (saldo awal belum dikonfirmasi, impor CSV berpratinjau,
  konfirmasi saldo awal nol massal beralasan, gate payroll.tax),
  status run termasuk menunggu persetujuan/disetujui + penanda
  run yang menunggu pemeriksa.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Payroll
  alias Hris.Payroll.Run

  @impl true
  def mount(_params, _session, socket) do
    today = Attendance.jakarta_today()

    {:ok,
     socket
     |> assign(:page_title, "Penggajian")
     |> assign(:config, Payroll.config())
     |> assign(:form, to_form(%{"year" => today.year, "month" => today.month}, as: :run))
     |> assign(:tax_csv_content, nil)
     |> assign(:tax_preview, nil)
     |> assign(:tax_preview_errors, [])
     |> assign(:tax_duplicate_mode, "skip")
     |> assign(:tax_import_result, nil)
     |> allow_upload(:tax_csv, accept: ~w(.csv), max_entries: 1, max_file_size: 5_000_000)
     |> load()}
  end

  defp load(socket) do
    user = socket.assigns.current_scope.user
    today = Attendance.jakarta_today()
    period = Payroll.period_for_payday(today.year, today.month)

    socket
    |> assign(:runs, Payroll.list_runs())
    |> assign(:rates, Payroll.current_overtime_rates())
    |> assign(:impact, Payroll.overtime_impact(period.period_start, period.period_end))
    |> assign(:period, period)
    |> assign(:can_tax, Payroll.can_tax?(user))
    |> assign(
      :tax_completeness,
      if(Payroll.can_tax?(user), do: Payroll.tax_completeness(today.year))
    )
  end

  @impl true
  def handle_event("create_run", %{"run" => %{"year" => year, "month" => month}}, socket) do
    user = socket.assigns.current_scope.user

    with {year, ""} <- Integer.parse(to_string(year)),
         {month, ""} <- Integer.parse(to_string(month)),
         true <- month in 1..12 do
      case Payroll.create_run(year, month, user) do
        {:ok, run} ->
          {:noreply, push_navigate(socket, to: ~p"/hr/penggajian/#{run}")}

        {:error, :unauthorized} ->
          {:noreply,
           put_flash(socket, :error, "Anda tidak memiliki izin membuat periode payroll.")}

        {:error, _changeset} ->
          {:noreply,
           socket
           |> put_flash(:error, "Periode gajian bulan itu sudah ada.")
           |> load()}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Tahun/bulan gajian tidak valid.")}
    end
  end

  def handle_event("validate_tax_upload", _params, socket), do: {:noreply, socket}

  def handle_event("preview_tax_import", _params, socket) do
    case consume_uploaded_entries(socket, :tax_csv, fn %{path: path}, _entry ->
           {:ok, File.read!(path)}
         end) do
      [content] ->
        socket =
          socket
          |> assign(:tax_csv_content, content)
          |> assign(:tax_import_result, nil)

        case Payroll.preview_tax_import(content) do
          {:ok, preview} ->
            {:noreply, socket |> assign(:tax_preview, preview) |> assign(:tax_preview_errors, [])}

          {:error, errors} ->
            {:noreply, socket |> assign(:tax_preview, nil) |> assign(:tax_preview_errors, errors)}
        end

      [] ->
        {:noreply, put_flash(socket, :error, "Pilih file CSV terlebih dahulu.")}
    end
  end

  def handle_event("set_tax_duplicate_mode", %{"duplicate_mode" => mode}, socket)
      when mode in ["skip", "update"] do
    {:noreply, assign(socket, :tax_duplicate_mode, mode)}
  end

  def handle_event("import_tax", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    cond do
      is_nil(socket.assigns.tax_csv_content) or is_nil(socket.assigns.tax_preview) ->
        {:noreply, put_flash(socket, :error, "Unggah dan pratinjau file CSV terlebih dahulu.")}

      true ->
        case Payroll.import_tax_profiles(
               socket.assigns.tax_csv_content,
               socket.assigns.tax_duplicate_mode,
               user,
               reason
             ) do
          {:ok, result} ->
            {:noreply,
             socket
             |> assign(:tax_import_result, result)
             |> assign(:tax_preview, nil)
             |> assign(:tax_csv_content, nil)
             |> put_flash(
               :info,
               "Impor pajak selesai: #{result.created} dibuat, #{result.updated} " <>
                 "diperbarui, #{result.skipped} dilewati, #{result.failed} gagal."
             )
             |> load()}

          {:error, :reason_required} ->
            {:noreply, put_flash(socket, :error, "Alasan batch impor wajib diisi.")}

          {:error, :unauthorized} ->
            {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin data pajak.")}

          {:error, errors} when is_list(errors) ->
            {:noreply, assign(socket, :tax_preview_errors, errors)}

          {:error, _other} ->
            {:noreply, put_flash(socket, :error, "Impor pajak gagal, coba lagi.")}
        end
    end
  end

  def handle_event("confirm_opening_zero", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    completeness = socket.assigns.tax_completeness
    employee_ids = Enum.map(completeness.opening_unconfirmed, & &1.id)

    case Payroll.confirm_opening_zero(employee_ids, completeness.tax_year, user, reason) do
      {:ok, %{confirmed: confirmed, skipped: skipped}} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Saldo awal nol terkonfirmasi untuk #{length(confirmed)} karyawan" <>
             if(skipped != [],
               do: ", #{length(skipped)} dilewati (periksa satu-satu)",
               else: ""
             ) <> "."
         )
         |> load()}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "Alasan konfirmasi saldo awal nol wajib diisi.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin data pajak.")}
    end
  end

  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rate_label(nil), do: "belum dikonfigurasi (TBD)"
  defp rate_label(0), do: "Rp 0 (eksplisit tidak dibayar)"
  defp rate_label(value) when is_integer(value), do: Payroll.format_rupiah(value)

  defp multiplier_label(nil), do: "belum dikonfigurasi (TBD)"
  defp multiplier_label(bp), do: "#{Float.round(bp / 10_000, 2)}x"

  defp source_label("database"), do: "versi database"
  defp source_label("env"), do: "env (fallback)"
  defp source_label(_other), do: "belum dikonfigurasi"

  defp tax_row_status_label(:valid), do: "Baru"
  defp tax_row_status_label(:duplicate), do: "Duplikat"
  defp tax_row_status_label(:error), do: "Error"
  defp tax_outcome_label(:created), do: "Dibuat"
  defp tax_outcome_label(:updated), do: "Diperbarui"
  defp tax_outcome_label(:skipped), do: "Dilewati"
  defp tax_outcome_label(:failed), do: "Gagal"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Penggajian
        <:subtitle>
          FR-07 — cut-off 21–20, gajian dan slip terbit tanggal 25.
          Alur maker-checker: draf → menunggu persetujuan → disetujui → terbit.
        </:subtitle>
        <:actions>
          <.link
            :if={
              Hris.Authorization.can?(@current_scope.user, "payroll.view") ||
                Hris.Authorization.can?(@current_scope.user, "payroll.manage")
            }
            navigate={~p"/hr/penggajian/rekap-bpjs"}
            id="payroll-bpjs-recap-link"
            class="btn btn-outline"
          >
            Rekap BPJS
          </.link>
          <.link navigate={~p"/hr/penggajian/thr"} id="payroll-thr-link" class="btn btn-outline">
            THR
          </.link>
          <.link navigate={~p"/hr/penggajian/tarif-lembur"} class="btn btn-outline">
            Tarif Lembur
          </.link>
          <.link
            :if={Hris.Authorization.can?(@current_scope.user, "salary_config.manage")}
            navigate={~p"/hr/penggajian/konfigurasi-gaji"}
            class="btn btn-primary"
          >
            Konfigurasi Gaji Karyawan
          </.link>
        </:actions>
      </.header>

      <div id="payroll-config-status" class="card bg-base-200 p-4 space-y-1">
        <p class="font-semibold">
          Tarif lembur berlaku (sumber: {source_label(@rates.source)}<span :if={@rates.effective_from}>, efektif {fmt_date(@rates.effective_from)}</span>)
        </p>
        <p>Tarif per jam: {rate_label(@rates.rate_per_hour)}</p>
        <p>Tarif flat per pengajuan: {rate_label(@rates.flat_rate)}</p>
        <p>Tarif flat Harian per jam (OI-09): {rate_label(@rates.daily_flat_per_hour)}</p>
        <p>Kelipatan lembur libur (OI-06): {multiplier_label(@rates.holiday_multiplier_bp)}</p>
        <p class="text-sm opacity-70">
          Yang belum dikonfigurasi membuat baris lembur terkait ditandai
          incomplete dan run tidak bisa diajukan. Isi/ubah di
          <.link navigate={~p"/hr/penggajian/tarif-lembur"} class="link">layar Tarif Lembur</.link>
          (izin payroll.rates).
        </p>
        <p
          :if={@impact.any_missing?}
          id="overtime-impact-warning"
          class="text-sm font-medium text-error"
        >
          Periode berjalan ({fmt_date(@period.period_start)} – {fmt_date(@period.period_end)}): {@impact.missing_requests} pengajuan lembur disetujui ({@impact.missing_employees} karyawan) tarifnya kosong — belum terbayar sampai tarif diisi.
        </p>
        <p :if={not @impact.any_missing?} id="overtime-impact-ok" class="text-sm">
          Periode berjalan: {@impact.total_requests} pengajuan lembur disetujui
          ({@impact.total_employees} karyawan); tidak ada yang tarifnya kosong
          (tarif kosong tanpa lembur disetujui tidak memblokir apa pun).
        </p>
        <p id="pph21-status">
          PPh 21 otomatis TER (PP 58/2023): masa pajak = bulan gajian,
          Desember/bulan berhenti rekonsiliasi setahun. Tarif 20% lebih
          tinggi tanpa NPWP/NIK valid: {if @config.pph21_no_npwp_surcharge_enabled,
            do: "AKTIF",
            else: "mati (menunggu konfirmasi konsultan pajak), slip hanya memberi peringatan"}.
        </p>
      </div>

      <div
        :if={@can_tax && @tax_completeness}
        id="tax-completeness-panel"
        class="card bg-base-200 p-4 space-y-2"
      >
        <p class="font-semibold">
          Kelengkapan data pajak {@tax_completeness.tax_year}
        </p>
        <p class="text-sm">
          Ringkasan: {length(@tax_completeness.missing_profile)} belum ada profil · {length(
            @tax_completeness.opening_unconfirmed
          )} saldo awal belum dikonfirmasi · {length(@tax_completeness.npwp_unchecked)} NPWP/NIK belum dicek · {length(
            @tax_completeness.npwp_missing
          )} tanpa NPWP/NIK valid.
        </p>
        <p :if={@tax_completeness.missing_profile == []} class="text-sm">
          Semua karyawan aktif sudah punya profil pajak (PTKP + klasifikasi).
        </p>
        <div :if={@tax_completeness.missing_profile != []} id="tax-missing-profile">
          <p class="text-sm font-medium text-error">
            Belum ada profil pajak — slip incomplete, run tidak bisa diajukan:
          </p>
          <ul class="list-disc ps-5 text-sm">
            <li :for={employee <- @tax_completeness.missing_profile}>
              <.link navigate={~p"/hr/karyawan/#{employee.id}"} class="link">
                {employee.name}
              </.link>
            </li>
          </ul>
        </div>
        <div :if={@tax_completeness.opening_unconfirmed != []} id="tax-opening-unconfirmed">
          <p class="text-sm font-medium text-warning">
            Saldo awal belum dikonfirmasi (angka 0 belum berarti mulai dari nol): {Enum.map_join(
              @tax_completeness.opening_unconfirmed,
              ", ",
              & &1.name
            )}
          </p>
          <.form
            for={%{}}
            id="confirm-opening-zero-form"
            phx-submit="confirm_opening_zero"
            class="flex flex-wrap items-end gap-2"
          >
            <label class="form-control">
              <span class="label-text">Alasan konfirmasi saldo awal nol (wajib)</span>
              <input
                type="text"
                name="reason"
                class="input input-bordered min-h-11"
                placeholder="mis. semua mulai dari nol tahun ini"
              />
            </label>
            <.button id="confirm-opening-zero">Konfirmasi Saldo Awal Nol Massal</.button>
          </.form>
        </div>
        <p :if={@tax_completeness.npwp_unchecked != []} id="tax-npwp-unchecked" class="text-sm">
          NPWP/NIK belum dicek: {Enum.map_join(@tax_completeness.npwp_unchecked, ", ", & &1.name)}
        </p>
        <p :if={@tax_completeness.npwp_missing != []} id="tax-npwp-missing" class="text-sm">
          Tanpa NPWP/NIK valid: {Enum.map_join(@tax_completeness.npwp_missing, ", ", & &1.name)}
        </p>
        <p
          :if={@tax_completeness.thr_missing_profile != []}
          id="tax-thr-missing-profile"
          class="text-sm font-medium text-error"
        >
          Penerima THR terbit tanpa profil pajak: {Enum.map_join(
            @tax_completeness.thr_missing_profile,
            ", ",
            & &1.name
          )} — slip THR tetap terbit, payroll bulan pembayaran THR incomplete
          sampai profil dilengkapi.
        </p>

        <div id="tax-import" class="border-t border-base-300 pt-3 space-y-2">
          <p class="font-semibold">Impor CSV profil pajak + saldo awal</p>
          <p class="text-sm opacity-70">
            Header: employee_code,tax_year,ptkp_status,tax_class,npwp_status,
            opening_gross,opening_pph21,opening_employee_contributions,opening_months,
            opening_zakat,annual_zakat,opening_source. Kolom nomor NPWP/NIK tidak
            diterima (hanya status). Pratinjau dry-run dulu, tidak menulis apa pun.
          </p>
          <a
            href={~p"/hr/penggajian/template-impor-pajak"}
            class="btn btn-outline btn-sm min-h-11"
            id="download-tax-template"
          >
            Unduh Template CSV
          </a>
          <.form
            for={%{}}
            id="tax-import-upload-form"
            phx-change="validate_tax_upload"
            phx-submit="preview_tax_import"
            class="flex flex-wrap items-end gap-2"
          >
            <.live_file_input upload={@uploads.tax_csv} class="file-input min-h-11" />
            <.button id="preview-tax-import">Pratinjau Impor</.button>
          </.form>
          <p :for={error <- @tax_preview_errors} class="text-sm text-error">{error}</p>

          <div :if={@tax_preview} id="tax-import-preview" class="space-y-2">
            <p class="text-sm">
              Pratinjau: {@tax_preview.total} baris — {@tax_preview.valid_count} baru, {@tax_preview.duplicate_count} duplikat, {@tax_preview.error_count} error.
              <span :if={@tax_preview.opening_columns_present?}>
                Kolom saldo awal hadir: saldo terkonfirmasi (termasuk nol eksplisit).
              </span>
            </p>
            <ul class="list-disc ps-5 text-sm">
              <li :for={row <- @tax_preview.rows} id={"tax-import-row-#{row.row_number}"}>
                Baris {row.row_number} {row.employee_code} ({row.tax_year}): {tax_row_status_label(
                  row.status
                )}
                <span :for={error <- row.errors} class="text-error">— {error}</span>
                <span :for={note <- row.notes} class="opacity-70">— {note}</span>
              </li>
            </ul>
            <.form
              for={%{}}
              id="tax-import-form"
              phx-submit="import_tax"
              class="flex flex-wrap items-end gap-2"
            >
              <label class="form-control">
                <span class="label-text">Duplikat</span>
                <select
                  name="duplicate_mode"
                  class="select select-bordered min-h-11"
                  phx-change="set_tax_duplicate_mode"
                >
                  <option value="skip" selected={@tax_duplicate_mode == "skip"}>
                    Lewati (skip)
                  </option>
                  <option value="update" selected={@tax_duplicate_mode == "update"}>
                    Perbarui (update)
                  </option>
                </select>
              </label>
              <label class="form-control">
                <span class="label-text">Alasan batch (wajib)</span>
                <input type="text" name="reason" class="input input-bordered min-h-11" />
              </label>
              <.button id="run-tax-import">Jalankan Impor</.button>
            </.form>
          </div>

          <div :if={@tax_import_result} id="tax-import-result" class="space-y-1">
            <p class="text-sm font-medium">
              Hasil impor: {@tax_import_result.created} dibuat, {@tax_import_result.updated} diperbarui, {@tax_import_result.skipped} dilewati, {@tax_import_result.failed} gagal.
            </p>
            <ul class="list-disc ps-5 text-sm">
              <li :for={row <- @tax_import_result.rows}>
                Baris {row.row_number} {row.employee_code}: {tax_outcome_label(row.outcome)}
                <span :for={message <- row.messages}>— {message}</span>
              </li>
            </ul>
          </div>
        </div>
        <p class="text-sm opacity-70">
          Isi/ubah data pajak satu-satu di halaman karyawan (bagian Data Pajak).
        </p>
      </div>

      <.form
        :if={Hris.Authorization.can?(@current_scope.user, "payroll.manage")}
        for={@form}
        id="create-run-form"
        phx-submit="create_run"
        class="flex flex-wrap gap-2 items-end"
      >
        <.input field={@form[:month]} type="number" label="Bulan gajian (1-12)" min="1" max="12" />
        <.input field={@form[:year]} type="number" label="Tahun gajian" />
        <.button>Buat Periode Payroll</.button>
      </.form>

      <div class="overflow-x-auto">
        <table class="table" id="payroll-runs">
          <thead>
            <tr>
              <th>Periode cut-off</th><th>Gajian</th><th>Status</th><th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={run <- @runs} id={"payroll-run-#{run.id}"}>
              <td>{fmt_date(run.period_start)} – {fmt_date(run.period_end)}</td>
              <td>{fmt_date(run.payday_date)}</td>
              <td>
                <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                  {Run.status_label(run.status)}
                </span>
                <span
                  :if={run.status == "menunggu_persetujuan"}
                  class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
                >
                  Menunggu pemeriksa
                </span>
              </td>
              <td>
                <.link navigate={~p"/hr/penggajian/#{run}"} class="btn btn-sm min-h-11">Buka</.link>
              </td>
            </tr>
            <tr :if={@runs == []} id="payroll-runs-empty">
              <td colspan="4">Belum ada periode payroll.</td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end
end
