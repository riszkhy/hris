defmodule HrisWeb.SlipGajiSayaLive do
  @moduledoc """
  Slip Gaji Saya (FR-07/FR-08): hanya slip terbit milik karyawan
  yang login. Slip draf dan slip karyawan lain tidak pernah tampil.
  Rincian BPJS porsi karyawan vs perusahaan ditampilkan terpisah;
  rincian PPh 21 TER/rekonsiliasi (Sprint 19 FR-17) ditampilkan
  dari snapshot slip. Slip THR terbit (FR-22 Sprint 23) tampil
  berdampingan berlabel jelas dengan catatan pajak bulan
  pembayaran; baris THR di slip gaji bulan itu adalah nominal
  yang sama masuk bruto TER.
  """
  use HrisWeb, :live_view

  import HrisWeb.TaxComponents

  alias Hris.Payroll
  alias Hris.Scheduling
  alias Hris.Thr

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    payslips =
      if employee, do: Payroll.list_published_payslips_for_employee(employee.id), else: []

    selected =
      cond do
        is_nil(employee) -> nil
        params["id"] -> Payroll.get_own_published_payslip(employee.id, params["id"])
        true -> List.first(payslips)
      end

    thr_payslips =
      if employee, do: Thr.list_published_payslips_for_employee(employee.id), else: []

    {:ok,
     socket
     |> assign(:page_title, "Slip Gaji Saya")
     |> assign(:employee, employee)
     |> assign(:payslips, payslips)
     |> assign(:thr_payslips, thr_payslips)
     |> assign(:selected, selected)
     |> assign(:adjustments, adjustments_for(selected))}
  end

  @impl true
  def handle_event("select_payslip", %{"id" => id}, socket) do
    selected = Payroll.get_own_published_payslip(socket.assigns.employee.id, id)

    {:noreply,
     socket |> assign(:selected, selected) |> assign(:adjustments, adjustments_for(selected))}
  end

  # Baris penyesuaian bernama tampil di slip karyawan (Sprint 22 §5.1).
  defp adjustments_for(nil), do: []

  defp adjustments_for(payslip) do
    Payroll.list_adjustments_for(payslip.payroll_run_id, payslip.employee_id)
  end

  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rp(amount), do: Payroll.format_rupiah(amount)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/slip-gaji-saya">
      <.header>
        Slip Gaji Saya
        <:subtitle>FR-07 — slip terbit Anda saja, gajian tanggal 25.</:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan. Hubungi HR untuk
          menghubungkan akun ini ke data karyawan Anda.
        </p>
      </div>

      <div
        :if={@employee && @payslips == [] && @thr_payslips == []}
        id="no-payslips"
        class="card bg-base-200 p-4"
      >
        <p class="font-semibold">Belum ada slip gaji terbit.</p>
        <p>Slip tampil di sini setelah HR menerbitkan payroll periode itu.</p>
      </div>

      <section :if={@thr_payslips != []} id="thr-payslips" class="space-y-3">
        <h2 class="text-lg font-semibold">Slip THR</h2>
        <article
          :for={slip <- @thr_payslips}
          id={"thr-payslip-#{slip.id}"}
          class="card bg-base-200 p-4 space-y-2"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="font-semibold">
              Slip THR {slip.thr_run.holiday_name} {slip.thr_run.year}
            </span>
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              Slip THR
            </span>
            <span
              :if={slip.manual_addition}
              class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              Tambah manual pasca-PHK
            </span>
          </p>
          <.list>
            <:item title="Hari raya">{fmt_date(slip.thr_run.holiday_date)}</:item>
            <:item title="Tanggal bayar">{fmt_date(slip.thr_run.payment_date)}</:item>
            <:item title="Masa kerja">{slip.service_months} bulan</:item>
            <:item title="Dasar upah sebulan">{rp(slip.wage_base_amount || 0)}</:item>
            <:item title="Rumus">{Thr.Payslip.formula_label(slip, slip.thr_run.multiplier_bp)}</:item>
            <:item title="Nominal THR (bruto)">
              <span class="font-bold" id={"thr-amount-#{slip.id}"}>{rp(slip.final_amount)}</span>
            </:item>
          </.list>
          <p class="text-sm opacity-80" id={"thr-tax-note-#{slip.id}"}>
            {Thr.tax_note(slip.thr_run)}
          </p>
          <p :if={slip.basis_note} class="text-sm opacity-80">{slip.basis_note}</p>
        </article>
      </section>

      <div :if={@payslips != []} class="space-y-4">
        <div class="flex flex-wrap gap-2" id="payslip-periods">
          <button
            :for={payslip <- @payslips}
            id={"payslip-period-#{payslip.id}"}
            phx-click="select_payslip"
            phx-value-id={payslip.id}
            class={["btn btn-sm", @selected && @selected.id == payslip.id && "btn-primary"]}
          >
            Gajian {fmt_date(payslip.payroll_run.payday_date)}
          </button>
        </div>

        <div :if={@selected} id="payslip-detail" class="card bg-base-200 p-4 space-y-2">
          <p class="font-semibold">
            Periode {fmt_date(@selected.payroll_run.period_start)} – {fmt_date(
              @selected.payroll_run.period_end
            )} · hadir {@selected.attendance_days} hari
          </p>
          <.list>
            <:item :if={@selected.basic_salary > 0} title="Gaji pokok">
              {rp(@selected.basic_salary)}
            </:item>
            <:item :if={@selected.allowance > 0} title="Tunjangan">{rp(@selected.allowance)}</:item>
            <:item :if={@selected.daily_wage_amount > 0} title="Upah harian">
              {rp(@selected.daily_wage_amount)}
            </:item>
            <:item title="Uang makan (per hari hadir)">{rp(@selected.meal_amount)}</:item>
            <:item title="Uang transport (per hari hadir)">{rp(@selected.transport_amount)}</:item>
            <:item title="Lembur disetujui">{rp(@selected.overtime_amount)}</:item>
            <:item
              :for={adjustment <- @adjustments}
              :if={adjustment.kind == "penambah"}
              title={adjustment.label}
            >
              {rp(adjustment.amount)}
            </:item>
            <:item title="Total bruto">{rp(@selected.gross_amount)}</:item>
            <:item
              :for={adjustment <- @adjustments}
              :if={adjustment.kind == "pengurang"}
              title={adjustment.label}
            >
              -{rp(adjustment.amount)}
            </:item>
            <:item title="Potongan BPJS karyawan">{rp(@selected.bpjs_employee_total)}</:item>
            <:item :if={@selected.pph21_amount >= 0} title="PPh 21">
              {rp(@selected.pph21_amount)}
            </:item>
            <:item :if={@selected.pph21_amount < 0} title="Pengembalian PPh 21">
              {rp(-@selected.pph21_amount)}
            </:item>
            <:item title="Gaji bersih">
              <span class="font-bold" id="payslip-net">{rp(@selected.net_amount)}</span>
            </:item>
          </.list>
          <.payslip_tax_detail slip={@selected} id="pph21-detail" />
          <div id="bpjs-breakdown" class="text-sm space-y-1">
            <p class="font-semibold">Rincian BPJS</p>
            <p>
              Kesehatan — karyawan {rp(@selected.bpjs_kesehatan_employee)}, perusahaan {rp(
                @selected.bpjs_kesehatan_employer
              )}
            </p>
            <p>
              JHT — karyawan {rp(@selected.bpjs_jht_employee)}, perusahaan {rp(
                @selected.bpjs_jht_employer
              )}
            </p>
            <p>
              JP — karyawan {rp(@selected.bpjs_jp_employee)}, perusahaan {rp(
                @selected.bpjs_jp_employer
              )}
            </p>
            <p>
              JKK — perusahaan {rp(@selected.bpjs_jkk_employer)} · JKM — perusahaan {rp(
                @selected.bpjs_jkm_employer
              )}
            </p>
            <p>
              Total porsi perusahaan {rp(@selected.bpjs_employer_total)} (tidak mengurangi gaji bersih).
            </p>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
