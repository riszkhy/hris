defmodule HrisWeb.Hr.PayrollLive.Index do
  @moduledoc """
  Daftar periode payroll + buat run baru (FR-07), izin payroll.view; buat run payroll.manage, konfigurasi salary_config.manage.
  Status konfigurasi tarif ditampilkan eksplisit: yang belum
  dikonfigurasi (OI-06/OI-09) tidak disembunyikan. Sprint 19
  FR-17: panel kelengkapan data pajak tahun berjalan (gate
  payroll.tax) + status flag tarif x120% tanpa NPWP.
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
     |> load()}
  end

  defp load(socket) do
    user = socket.assigns.current_scope.user
    today = Attendance.jakarta_today()

    socket
    |> assign(:runs, Payroll.list_runs())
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

  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp config_label(nil), do: "belum dikonfigurasi (TBD)"
  defp config_label(value) when is_integer(value), do: Payroll.format_rupiah(value)
  defp config_label(value), do: to_string(value)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Penggajian
        <:subtitle>
          FR-07 — cut-off 21–20, gajian dan slip terbit tanggal 25.
        </:subtitle>
        <:actions>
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
        <p class="font-semibold">Konfigurasi tarif lembur</p>
        <p>Tarif per jam: {config_label(@config.overtime_rate_per_hour)}</p>
        <p>Tarif flat per pengajuan: {config_label(@config.overtime_flat_rate)}</p>
        <p>Tarif flat Harian per jam (OI-09): {config_label(@config.overtime_daily_flat_per_hour)}</p>
        <p>Kelipatan lembur libur (OI-06): {config_label(@config.overtime_holiday_multiplier)}</p>
        <p class="text-sm opacity-70">
          Yang belum dikonfigurasi membuat baris lembur terkait ditandai
          incomplete dan run tidak bisa diterbitkan.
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
        <p :if={@tax_completeness.missing_profile == []} class="text-sm">
          Semua karyawan aktif sudah punya profil pajak (PTKP + klasifikasi).
        </p>
        <div :if={@tax_completeness.missing_profile != []} id="tax-missing-profile">
          <p class="text-sm font-medium text-error">
            Belum ada profil pajak — slip incomplete, run tidak bisa diterbitkan:
          </p>
          <ul class="list-disc ps-5 text-sm">
            <li :for={employee <- @tax_completeness.missing_profile}>
              <.link navigate={~p"/hr/karyawan/#{employee.id}"} class="link">
                {employee.name}
              </.link>
            </li>
          </ul>
        </div>
        <p :if={@tax_completeness.npwp_unchecked != []} id="tax-npwp-unchecked" class="text-sm">
          NPWP/NIK belum dicek: {Enum.map_join(@tax_completeness.npwp_unchecked, ", ", & &1.name)}
        </p>
        <p :if={@tax_completeness.npwp_missing != []} id="tax-npwp-missing" class="text-sm">
          Tanpa NPWP/NIK valid: {Enum.map_join(@tax_completeness.npwp_missing, ", ", & &1.name)}
        </p>
        <p class="text-sm opacity-70">
          Isi/ubah data pajak di halaman karyawan (bagian Data Pajak).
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
              <td><span class="badge">{Run.status_label(run.status)}</span></td>
              <td>
                <.link navigate={~p"/hr/penggajian/#{run}"} class="btn btn-sm">Buka</.link>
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
