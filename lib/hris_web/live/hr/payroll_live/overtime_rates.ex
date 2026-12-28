defmodule HrisWeb.Hr.PayrollLive.OvertimeRates do
  @moduledoc """
  Tarif Lembur di aplikasi (Sprint 22 FR-20 §4.1): nilai berlaku
  hari ini + sumbernya (versi database/env/belum dikonfigurasi),
  formulir versi baru efektif-tanggal + alasan wajib (gate
  `payroll.rates`; melihat gate `payroll.view`), riwayat versi.
  Versi tidak diedit/dihapus; field kosong = belum dikonfigurasi,
  0 eksplisit = memang tidak dibayar. Angka tarif keputusan
  perusahaan (OI-67), tidak ada nilai bawaan.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Payroll

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Tarif Lembur")
     |> load()}
  end

  defp load(socket) do
    today = Attendance.jakarta_today()
    period = Payroll.period_for_payday(today.year, today.month)

    socket
    |> assign(:rates, Payroll.current_overtime_rates())
    |> assign(:versions, Payroll.list_overtime_rate_configs())
    |> assign(:impact, Payroll.overtime_impact(period.period_start, period.period_end))
    |> assign(:period, period)
    |> assign(
      :form,
      to_form(
        %{
          "effective_from" => Date.to_iso8601(today),
          "rate_per_hour" => "",
          "flat_rate" => "",
          "daily_flat_per_hour" => "",
          "holiday_multiplier" => "",
          "monthly_cap_minutes" => "",
          "reason" => ""
        },
        as: :rate_config
      )
    )
  end

  @impl true
  def handle_event("create_version", %{"rate_config" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    case parse_multiplier(attrs["holiday_multiplier"]) do
      {:ok, multiplier_bp} ->
        attrs =
          attrs
          |> Map.delete("holiday_multiplier")
          |> Map.put("holiday_multiplier_bp", multiplier_bp)

        case Payroll.create_overtime_rate_config(attrs, user) do
          {:ok, _config} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "Versi tarif lembur tersimpan. Pemegang payroll.approve + payroll.manage dikabari."
             )
             |> load()}

          {:error, :unauthorized} ->
            {:noreply,
             put_flash(socket, :error, "Anda tidak memiliki izin mengelola tarif lembur.")}

          {:error, changeset} ->
            {:noreply,
             socket
             |> put_flash(
               :error,
               "Versi tarif tidak valid: tanggal efektif + alasan wajib, nominal tidak boleh negatif."
             )
             |> assign(:form, to_form(changeset, as: :rate_config))}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Kelipatan libur harus angka > 0, mis. 2 atau 2.5.")}
    end
  end

  # Kelipatan diisi manusia sebagai "2"/"2.5", disimpan basis poin.
  defp parse_multiplier(value) when value in [nil, ""], do: {:ok, nil}

  defp parse_multiplier(value) do
    case Float.parse(String.replace(String.trim(value), ",", ".")) do
      {multiplier, ""} when multiplier > 0 -> {:ok, round(multiplier * 10_000)}
      _ -> :error
    end
  end

  defp fmt_date(nil), do: "-"
  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")

  defp rate_label(nil), do: "belum dikonfigurasi"
  defp rate_label(0), do: "Rp 0 (eksplisit tidak dibayar)"
  defp rate_label(value), do: Payroll.format_rupiah(value)

  defp multiplier_label(nil), do: "belum dikonfigurasi"
  defp multiplier_label(bp), do: "#{Float.round(bp / 10_000, 2)}x"

  defp source_label("database"), do: "versi database"
  defp source_label("env"), do: "env (fallback, belum ada versi database)"
  defp source_label(_other), do: "belum dikonfigurasi"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Tarif Lembur
        <:subtitle>
          FR-20 — berversi efektif-tanggal + alasan. Kosong berarti belum
          dikonfigurasi (slip incomplete); isi 0 bila komponen memang tidak dibayar.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian"} class="btn btn-ghost">Kembali ke Penggajian</.link>
        </:actions>
      </.header>

      <div class="mt-3 grid grid-cols-2 gap-2 text-center text-sm md:grid-cols-4">
        <div class="rounded-box p-3 ring-1 ring-base-300">
          <p class="text-lg font-semibold">{rate_label(@rates.rate_per_hour)}</p>
          <p class="text-base-content/60">Tarif per jam</p>
        </div>
        <div class="rounded-box p-3 ring-1 ring-base-300">
          <p class="text-lg font-semibold">{rate_label(@rates.flat_rate)}</p>
          <p class="text-base-content/60">Flat per pengajuan</p>
        </div>
        <div class="rounded-box p-3 ring-1 ring-base-300">
          <p class="text-lg font-semibold">{rate_label(@rates.daily_flat_per_hour)}</p>
          <p class="text-base-content/60">Flat Harian per jam</p>
        </div>
        <div class="rounded-box p-3 ring-1 ring-base-300">
          <p class="text-lg font-semibold">{multiplier_label(@rates.holiday_multiplier_bp)}</p>
          <p class="text-base-content/60">Kelipatan libur</p>
        </div>
      </div>
      <p id="overtime-rates-source" class="mt-2 text-sm opacity-70">
        Nilai berlaku hari ini, sumber: {source_label(@rates.source)}<span :if={@rates.effective_from}> (efektif {fmt_date(@rates.effective_from)})</span>.
        Batas akumulasi bulanan: {if @rates.monthly_cap_minutes,
          do: "#{@rates.monthly_cap_minutes} menit",
          else: "belum dikonfigurasi"}.
        <span :if={@rates.source == "database"}>
          Env berhenti berpengaruh untuk run berikutnya.
        </span>
      </p>

      <div
        :if={@impact.any_missing?}
        id="overtime-impact-warning"
        class="alert alert-error mt-3"
      >
        <p>
          Periode berjalan ({fmt_date(@period.period_start)} – {fmt_date(@period.period_end)}): {@impact.missing_requests} pengajuan lembur disetujui ({@impact.missing_employees} karyawan) tarifnya belum dikonfigurasi — slipnya incomplete dan run tidak
          bisa diajukan sampai tarif diisi.
        </p>
      </div>
      <p :if={not @impact.any_missing?} id="overtime-impact-ok" class="mt-3 text-sm">
        Periode berjalan: {@impact.total_requests} pengajuan lembur disetujui
        ({@impact.total_employees} karyawan), semua kebutuhan tarifnya terisi
        atau tidak ada lembur disetujui.
      </p>

      <.form
        :if={Hris.Authorization.can?(@current_scope.user, "payroll.rates")}
        for={@form}
        id="overtime-rate-form"
        phx-submit="create_version"
        class="card bg-base-200 mt-4 grid gap-2 p-4 sm:grid-cols-2"
      >
        <p class="font-semibold sm:col-span-2">Versi tarif baru</p>
        <.input field={@form[:effective_from]} type="date" label="Berlaku mulai" required />
        <.input
          field={@form[:rate_per_hour]}
          type="number"
          label="Tarif per jam (Rp, kosong = belum dikonfigurasi)"
          min="0"
        />
        <.input
          field={@form[:flat_rate]}
          type="number"
          label="Tarif flat per pengajuan (Rp)"
          min="0"
        />
        <.input
          field={@form[:daily_flat_per_hour]}
          type="number"
          label="Tarif flat Harian per jam (Rp)"
          min="0"
        />
        <.input
          field={@form[:holiday_multiplier]}
          type="text"
          label="Kelipatan libur (mis. 2 atau 2.5)"
        />
        <.input
          field={@form[:monthly_cap_minutes]}
          type="number"
          label="Batas akumulasi bulanan (menit)"
          min="1"
        />
        <.input field={@form[:reason]} type="text" label="Alasan (wajib)" required />
        <div class="sm:col-span-2">
          <.button>Simpan Versi Tarif</.button>
          <p class="mt-1 text-sm opacity-70">
            Field yang dikosongkan pada versi baru berarti belum dikonfigurasi
            untuk field itu (tidak mewarisi versi lama).
          </p>
        </div>
      </.form>
      <p
        :if={not Hris.Authorization.can?(@current_scope.user, "payroll.rates")}
        id="overtime-rates-readonly"
        class="mt-3 text-sm opacity-70"
      >
        Anda hanya bisa melihat tarif. Mengisi versi baru butuh izin payroll.rates
        (System Admin memberikannya lewat matriks Setting).
      </p>

      <h2 class="mt-5 text-lg font-semibold">Riwayat versi</h2>
      <p :if={@versions == []} id="overtime-rate-versions-empty" class="text-sm">
        Belum ada versi database. Nilai env (bila ada) yang berlaku.
      </p>
      <div class="mt-2 space-y-3">
        <article
          :for={version <- @versions}
          id={"overtime-rate-version-#{version.id}"}
          class="rounded-box p-4 ring-1 ring-base-300"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="font-semibold">Efektif {fmt_date(version.effective_from)}</span>
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              oleh {(version.created_by && version.created_by.email) || "—"}
            </span>
          </p>
          <dl class="mt-2 space-y-1 text-sm">
            <div class="flex gap-2">
              <dt class="text-base-content/60">Per jam</dt>
              <dd>{rate_label(version.rate_per_hour)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Flat</dt>
              <dd>{rate_label(version.flat_rate)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Flat Harian/jam</dt>
              <dd>{rate_label(version.daily_flat_per_hour)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Kelipatan libur</dt>
              <dd>{multiplier_label(version.holiday_multiplier_bp)}</dd>
            </div>
            <div class="flex gap-2">
              <dt class="text-base-content/60">Batas bulanan</dt>
              <dd>
                {if version.monthly_cap_minutes,
                  do: "#{version.monthly_cap_minutes} menit",
                  else: "belum dikonfigurasi"}
              </dd>
            </div>
          </dl>
          <p class="mt-1 text-sm">Alasan: {version.reason}</p>
        </article>
      </div>
    </Layouts.app>
    """
  end
end
