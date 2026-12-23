defmodule HrisWeb.Hr.PayrollLive.Show do
  @moduledoc """
  Detail periode payroll (FR-07), izin payroll.view; generate/koreksi payroll.manage, terbit payroll.publish: generate ulang
  slip draf, daftar karyawan berkonfigurasi belum lengkap, koreksi
  komponen + override PPh 21 beralasan dengan audit, terbitkan run.
  Run terbit immutable dan slipnya terlihat karyawan. Sprint 19
  FR-17: rincian pajak per slip, penanda masa pajak terakhir
  (bulan berhenti), ekspor laporan PPh 21 + berkas siap converter.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents
  import HrisWeb.TaxComponents

  alias Hris.Employees
  alias Hris.Employees.Employee
  alias Hris.Payroll
  alias Hris.Payroll.Payslip
  alias Hris.Payroll.Run

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Detail Penggajian")
     |> assign(:selected_payslip_id, nil)
     # Filter departemen khusus laporan payroll (Sprint 11); layar
     # rincian sendiri tetap menampilkan semua slip run.
     |> assign(:departments, Employees.list_departments())
     |> assign(:export_department_id, "")
     |> load(id)}
  end

  defp load(socket, id) do
    run = Payroll.get_run!(id)

    selected =
      Enum.find(
        run.payslips,
        &(to_string(&1.id) == to_string(socket.assigns.selected_payslip_id))
      )

    socket
    |> assign(:run, run)
    |> assign(:missing, Payroll.missing_config_employees(run))
    |> assign(:selected, selected)
    |> assign(
      :correction_form,
      selected &&
        to_form(
          Map.new(Payroll.correctable_fields(), fn field ->
            {Atom.to_string(field), Map.fetch!(selected, field)}
          end),
          as: :correction
        )
    )
    |> assign(:corrections, selected && Payroll.list_corrections(selected.id))
  end

  @impl true
  def handle_event("generate", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.generate_payslips(socket.assigns.run, user) do
      {:ok, %{generated: generated, incomplete: incomplete, missing: missing}} ->
        message =
          "#{generated} slip draf dibuat" <>
            if(incomplete > 0, do: ", #{incomplete} incomplete", else: "") <>
            if(missing != [],
              do: ", #{length(missing)} karyawan konfigurasi belum lengkap",
              else: ""
            ) <>
            "."

        {:noreply, socket |> put_flash(:info, message) |> load(socket.assigns.run.id)}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Run sudah terbit dan tidak bisa digenerate ulang.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("publish", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.publish_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket |> put_flash(:info, "Slip gaji diterbitkan.") |> load(socket.assigns.run.id)}

      {:error, :no_payslips} ->
        {:noreply, put_flash(socket, :error, "Belum ada slip. Generate dulu.")}

      {:error, :incomplete_payslips} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Masih ada slip incomplete (tarif/kelipatan atau data pajak belum lengkap), belum bisa diterbitkan."
         )}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Run sudah terbit.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin menerbitkan slip gaji.")}
    end
  end

  def handle_event("export_filter", %{"department_id" => department_id}, socket) do
    {:noreply, assign(socket, :export_department_id, department_id)}
  end

  def handle_event("select_payslip", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:selected_payslip_id, id) |> load(socket.assigns.run.id)}
  end

  def handle_event("correct", %{"correction" => attrs}, socket) do
    user = socket.assigns.current_scope.user
    {reason, attrs} = Map.pop(attrs, "reason")

    case Payroll.correct_payslip(socket.assigns.selected, attrs, user, reason) do
      {:ok, _payslip} ->
        {:noreply,
         socket
         |> put_flash(:info, "Koreksi tersimpan dan tercatat audit.")
         |> load(socket.assigns.run.id)}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Slip terbit tidak bisa dikoreksi.")}

      {:error, :negative_amount} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Nominal koreksi tidak boleh negatif (PPh 21 negatif hanya pengembalian rekonsiliasi masa terakhir)."
         )}

      {:error, :pph21_reason_required} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Override PPh 21 wajib alasan: isi alasan koreksi lalu simpan lagi."
         )}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("mark_tax_final", %{"marked" => marked}, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.mark_tax_final_period(socket.assigns.selected, marked == "true", user) do
      {:ok, _payslip} ->
        {:noreply,
         socket
         |> put_flash(:info, "Penanda masa pajak terakhir diperbarui, PPh 21 dihitung ulang.")
         |> load(socket.assigns.run.id)}

      {:error, :not_pegawai_tetap} ->
        {:noreply, put_flash(socket, :error, "Masa terakhir hanya untuk pegawai tetap (pajak).")}

      {:error, :december_final_period} ->
        {:noreply,
         put_flash(socket, :error, "Desember selalu masa pajak terakhir pegawai tetap.")}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Slip terbit tidak bisa diubah.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rp(amount), do: Payroll.format_rupiah(amount)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Penggajian {fmt_date(@run.payday_date)}
        <:subtitle>
          Cut-off {fmt_date(@run.period_start)} – {fmt_date(@run.period_end)} ·
          Status {Run.status_label(@run.status)}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian"} class="btn btn-ghost">Kembali</.link>
          <button
            :if={
              @run.status == "draft" &&
                Hris.Authorization.can?(@current_scope.user, "payroll.manage")
            }
            id="generate-payslips"
            phx-click="generate"
            class="btn btn-primary"
          >
            Generate Slip Draf
          </button>
          <button
            :if={
              @run.status == "draft" &&
                Hris.Authorization.can?(@current_scope.user, "payroll.publish")
            }
            id="publish-run"
            phx-click="publish"
            class="btn btn-secondary"
          >
            Terbitkan Slip
          </button>
        </:actions>
      </.header>

      <p :if={@run.status == "draft"} class="text-sm opacity-70">
        Generate ulang menghapus slip draf beserta koreksinya. PPh 21
        dihitung otomatis (TER/rekonsiliasi); koreksi komponen
        menghitung ulang pajaknya, override PPh 21 wajib alasan.
        Koreksi dilakukan sebelum diterbitkan (jendela 21–25) dan
        tercatat audit. Masa pajak = bulan gajian {fmt_date(@run.payday_date)}.
      </p>

      <div
        :if={Enum.any?(@run.payslips, &(&1.pph21_amount < 0))}
        id="pph21-refund-reminder"
        class="alert alert-info mt-3"
      >
        <p>
          Ada pengembalian kelebihan potong PPh 21 pada masa ini: wajib
          dikembalikan ke karyawan beserta bukti pemotongan paling lambat
          akhir bulan berikutnya.
        </p>
      </div>

      <div
        :if={Hris.Authorization.can?(@current_scope.user, "reports.export_payroll")}
        class="mt-3 flex flex-wrap items-end gap-3"
      >
        <.form for={%{}} id="payroll-export-filter" phx-change="export_filter">
          <label class="form-control">
            <span class="label-text">Departemen (laporan)</span>
            <select
              name="department_id"
              class="select select-bordered min-h-11"
              id="payroll-export-department"
            >
              <option value="" selected={@export_department_id == ""}>Semua departemen</option>
              <option
                :for={department <- @departments}
                value={department.id}
                selected={@export_department_id == to_string(department.id)}
              >
                {department.name}
              </option>
            </select>
          </label>
        </.form>
        <.report_export_button
          id="unduh-laporan-payroll"
          report="payroll"
          params={%{"run_id" => @run.id, "department_id" => @export_department_id}}
          datasets={[
            {"slip", "Rincian slip"},
            {"belum_ada_slip", "Belum ada slip"}
          ]}
          pdf_note="PDF ringkasan saja; rincian komponen lengkap hanya di CSV/XLSX."
        />
        <.report_export_button
          id="unduh-laporan-pph21"
          report="pph21"
          params={%{"run_id" => @run.id, "department_id" => @export_department_id}}
          datasets={[
            {"rekap", "Rekap masa"},
            {"bpmp", "BPMP (siap converter)"},
            {"bpa1", "BPA1 (siap converter)"},
            {"bp21", "BP21 (siap converter)"},
            {"tahunan", "Rekap tahunan"}
          ]}
          pdf_note="PDF rekap masa ringkas; BPMP/BPA1/BP21 siap converter (kolom identitas dikosongkan, cocokkan template resmi Coretax) hanya CSV/XLSX."
        />
      </div>

      <div :if={@missing != []} id="missing-config-list" class="alert alert-warning">
        <div>
          <p class="font-semibold">Konfigurasi gaji belum lengkap (tidak dibuatkan slip):</p>
          <ul class="list-disc ps-5">
            <li :for={entry <- @missing}>
              {entry.employee.name} — {Enum.join(entry.reasons, "; ")}
            </li>
          </ul>
          <.link
            :if={Hris.Authorization.can?(@current_scope.user, "salary_config.manage")}
            navigate={~p"/hr/penggajian/konfigurasi-gaji"}
            class="link"
          >
            Lengkapi konfigurasi gaji
          </.link>
        </div>
      </div>

      <%!-- HP: kartu per slip (poles mobile 16 Des 2026) --%>
      <div class="mt-3 space-y-3 md:hidden">
        <article
          :for={payslip <- @run.payslips}
          id={"payslip-mobile-#{payslip.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="font-semibold">{payslip.employee.name}</p>
          <p class="mt-1 flex flex-wrap gap-1">
            <span class="badge badge-outline">
              {Employee.status_label(payslip.employee_status)}
            </span>
            <span :if={payslip.incomplete} class="badge badge-error">Incomplete</span>
            <span :if={payslip.pph21_override} class="badge badge-warning">Override PPh 21</span>
            <span :if={payslip.tax_final_period} class="badge badge-outline">Masa terakhir</span>
          </p>
          <p :for={warning <- payslip.warnings} class="mt-1 text-sm text-error">{warning}</p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Hadir</dt>
              <dd>{payslip.attendance_days} hari</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Bruto</dt>
              <dd>{rp(payslip.gross_amount)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">BPJS karyawan</dt>
              <dd>{rp(payslip.bpjs_employee_total)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">
                PPh 21 ({Payslip.pph21_method_label(payslip.pph21_method)})
              </dt>
              <dd>{rp(payslip.pph21_amount)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Bersih</dt>
              <dd class="font-semibold">{rp(payslip.net_amount)}</dd>
            </div>
          </dl>
          <button
            id={"select-payslip-mobile-#{payslip.id}"}
            phx-click="select_payslip"
            phx-value-id={payslip.id}
            class="btn btn-outline mt-3 min-h-11 w-full"
          >
            Rincian &amp; Koreksi
          </button>
        </article>
        <p :if={@run.payslips == []} id="payslips-empty-mobile" class="text-sm">
          Belum ada slip. Klik Generate Slip Draf.
        </p>
      </div>

      <div class="hidden overflow-x-auto md:block">
        <table class="table" id="payslips">
          <thead>
            <tr>
              <th>Karyawan</th><th>Hadir</th><th>Bruto</th><th>BPJS karyawan</th>
              <th>PPh 21</th><th>Bersih</th><th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={payslip <- @run.payslips} id={"payslip-#{payslip.id}"}>
              <td>
                {payslip.employee.name}
                <span class="badge">{Employee.status_label(payslip.employee_status)}</span>
                <span :if={payslip.incomplete} class="badge badge-error">Incomplete</span>
                <span :if={payslip.pph21_override} class="badge badge-warning">Override</span>
                <span :if={payslip.tax_final_period} class="badge badge-outline">Masa terakhir</span>
                <p :for={warning <- payslip.warnings} class="text-sm text-error">{warning}</p>
              </td>
              <td>{payslip.attendance_days} hari</td>
              <td>{rp(payslip.gross_amount)}</td>
              <td>{rp(payslip.bpjs_employee_total)}</td>
              <td>
                {rp(payslip.pph21_amount)}
                <span class="block text-xs opacity-70">
                  {Payslip.pph21_method_label(payslip.pph21_method)}
                </span>
              </td>
              <td class="font-semibold">{rp(payslip.net_amount)}</td>
              <td>
                <button
                  id={"select-payslip-#{payslip.id}"}
                  phx-click="select_payslip"
                  phx-value-id={payslip.id}
                  class="btn btn-sm"
                >
                  Rincian
                </button>
              </td>
            </tr>
            <tr :if={@run.payslips == []} id="payslips-empty">
              <td colspan="7">Belum ada slip. Klik Generate Slip Draf.</td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@selected} id="selected-payslip-tax" class="card bg-base-200 p-4 mt-3 space-y-2">
        <p class="font-semibold">Slip {@selected.employee.name}</p>
        <.payslip_tax_detail slip={@selected} id="hr-pph21-detail" />
        <div
          :if={
            @run.status == "draft" &&
              Hris.Authorization.can?(@current_scope.user, "payroll.manage") &&
              @selected.tax_class == "pegawai_tetap"
          }
          class="flex flex-wrap gap-2"
        >
          <button
            :if={not @selected.tax_final_period}
            id="mark-tax-final"
            phx-click="mark_tax_final"
            phx-value-marked="true"
            class="btn btn-outline min-h-11"
          >
            Tandai Masa Pajak Terakhir (Bulan Berhenti)
          </button>
          <button
            :if={@selected.tax_final_period && @run.payday_date.month != 12}
            id="unmark-tax-final"
            phx-click="mark_tax_final"
            phx-value-marked="false"
            class="btn btn-outline min-h-11"
          >
            Lepas Penanda Masa Terakhir
          </button>
        </div>
      </div>

      <div
        :if={
          @selected && @run.status == "draft" &&
            Hris.Authorization.can?(@current_scope.user, "payroll.manage")
        }
        id="correction-panel"
        class="card bg-base-200 p-4 space-y-3"
      >
        <p class="font-semibold">Koreksi slip {@selected.employee.name}</p>
        <p class="text-sm opacity-70">
          BPJS porsi perusahaan {rp(@selected.bpjs_employer_total)} tidak
          mengurangi gaji bersih. Koreksi komponen upah tidak menghitung
          ulang BPJS — koreksi potongan BPJS karyawan secara eksplisit
          bila perlu — tetapi menghitung ulang PPh 21 mesin (override
          dipertahankan + peringatan). Mengubah PPh 21 = override,
          alasan wajib.
        </p>
        <.form
          for={@correction_form}
          id="correction-form"
          phx-submit="correct"
          class="grid gap-2 sm:grid-cols-2"
        >
          <.input
            field={@correction_form[:basic_salary]}
            type="number"
            label="Gaji pokok (Rp)"
            min="0"
          />
          <.input field={@correction_form[:allowance]} type="number" label="Tunjangan (Rp)" min="0" />
          <.input
            field={@correction_form[:daily_wage_amount]}
            type="number"
            label="Upah harian total (Rp)"
            min="0"
          />
          <.input
            field={@correction_form[:meal_amount]}
            type="number"
            label="Uang makan (Rp)"
            min="0"
          />
          <.input
            field={@correction_form[:transport_amount]}
            type="number"
            label="Uang transport (Rp)"
            min="0"
          />
          <.input
            field={@correction_form[:overtime_amount]}
            type="number"
            label="Lembur (Rp)"
            min="0"
          />
          <.input
            field={@correction_form[:bpjs_employee_total]}
            type="number"
            label="Potongan BPJS karyawan (Rp)"
            min="0"
          />
          <.input
            field={@correction_form[:pph21_amount]}
            type="number"
            label="PPh 21 final (Rp) — ubah = override"
          />
          <.input
            field={@correction_form[:reason]}
            type="text"
            label="Alasan koreksi (wajib bila override PPh 21)"
          />
          <.button>Simpan Koreksi</.button>
        </.form>

        <div :if={@corrections != []} id="correction-audit">
          <p class="font-semibold">Audit koreksi</p>
          <ul class="list-disc ps-5 text-sm">
            <li :for={correction <- @corrections}>
              {correction.field}: {rp(correction.old_value)} → {rp(correction.new_value)} oleh {(correction.corrected_by &&
                                                                                                   correction.corrected_by.email) ||
                "—"}
              <span :if={correction.reason}>({correction.reason})</span>
            </li>
          </ul>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
