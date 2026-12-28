defmodule HrisWeb.Hr.ThrLive.Index do
  @moduledoc """
  Penggajian → THR (FR-22 Sprint 23 §4.1/§9): daftar run THR +
  buat run baru. Hari raya dari daftar usulan + lainnya, tanggal
  hari raya diisi HR (sistem tidak mengarang kalender hari raya),
  tanggal bayar default H-7 dengan peringatan bila lewat H-7,
  pengali default 1x, kelompok penerima semua/daftar terpilih
  (sistem tidak menyimpan agama). Izin payroll.view/approve untuk
  membuka, payroll.manage untuk membuat.
  """
  use HrisWeb, :live_view

  alias Hris.Payroll
  alias Hris.Thr
  alias Hris.Thr.Run

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "THR")
     |> assign(:form, to_form(%{}, as: :thr_run))
     |> assign(:employees, Thr.list_active_employees())
     |> load()}
  end

  defp load(socket) do
    runs =
      Enum.map(Thr.list_runs(), fn run ->
        %{run: run, totals: Thr.run_totals(run)}
      end)

    assign(socket, :runs, runs)
  end

  @impl true
  def handle_event("create_run", %{"thr_run" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.create_run(attrs, user) do
      {:ok, run} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Run THR #{run.holiday_name} #{run.year} dibuat sebagai draf. " <>
             "Generate penerima untuk menghitung THR."
         )
         |> push_navigate(to: ~p"/hr/penggajian/thr/#{run.id}")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin membuat run THR.")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Run THR belum valid: #{changeset_errors(changeset)}")
         |> assign(:form, to_form(attrs, as: :thr_run))
         |> load()}
    end
  end

  defp changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} ->
      "#{field} #{Enum.join(messages, ", ")}"
    end)
  end

  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rp(amount), do: Payroll.format_rupiah(amount)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian/thr">
      <.header>
        THR
        <:subtitle>
          FR-22 — THR keagamaan terhitung dari masa kerja + upah sebulan,
          maker-checker persis payroll. Tanggal hari raya diisi HR;
          tanggal bayar paling lambat H-7.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian"} class="btn btn-outline">Penggajian</.link>
        </:actions>
      </.header>

      <div
        :if={Thr.can_manage?(@current_scope.user)}
        id="create-thr-run-card"
        class="card bg-base-200 p-4 space-y-3"
      >
        <p class="font-semibold">Buat run THR</p>
        <p class="text-sm opacity-70">
          Sistem tidak menyimpan agama karyawan dan tidak mengarang tanggal
          hari raya: pilih kelompok penerima (semua/daftar) lalu kecualikan
          per karyawan beralasan di detail run bila hari rayanya berbeda.
          Idul Adha termasuk THR atau tidak adalah keputusan perusahaan —
          pilih hanya bila memang dibayarkan.
        </p>
        <.form
          for={@form}
          id="create-thr-run-form"
          phx-submit="create_run"
          class="grid gap-3 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text">Hari raya</span>
            <select name="thr_run[holiday_key]" class="select select-bordered min-h-11" required>
              <option value="">Pilih hari raya</option>
              <option :for={key <- Run.holiday_keys()} value={key}>
                {Run.holiday_label(key)}
              </option>
            </select>
          </label>
          <.input
            field={@form[:holiday_name]}
            type="text"
            label="Nama hari raya (wajib untuk Lainnya)"
            placeholder="mis. Hari Raya ..."
          />
          <.input field={@form[:holiday_date]} type="date" label="Tanggal hari raya" required />
          <.input
            field={@form[:payment_date]}
            type="date"
            label="Tanggal bayar (kosong = H-7)"
          />
          <.input
            field={@form[:multiplier]}
            type="text"
            label="Pengali THR (default 1)"
            placeholder="1"
          />
          <label class="form-control">
            <span class="label-text">Kelompok penerima</span>
            <select name="thr_run[recipient_mode]" class="select select-bordered min-h-11">
              <option value="semua">Semua karyawan aktif</option>
              <option value="daftar">Daftar terpilih di bawah</option>
            </select>
          </label>
          <fieldset class="sm:col-span-2">
            <legend class="label-text">
              Penerima terpilih (hanya dipakai bila kelompok = daftar terpilih)
            </legend>
            <div class="mt-1 grid max-h-56 gap-1 overflow-y-auto sm:grid-cols-2">
              <label
                :for={employee <- @employees}
                class="flex min-h-11 items-center gap-2 rounded-box px-2 ring-1 ring-base-300"
              >
                <input
                  type="checkbox"
                  name="thr_run[recipient_employee_ids][]"
                  value={employee.id}
                  class="checkbox"
                />
                <span class="text-sm">
                  {employee.name} ({employee.employee_code}) · {Hris.Employees.Employee.status_label(
                    employee.status
                  )}
                </span>
              </label>
              <p :if={@employees == []} class="text-sm opacity-70">
                Belum ada karyawan aktif.
              </p>
            </div>
          </fieldset>
          <.button id="create-thr-run" class="sm:col-span-2">Buat Run THR Draf</.button>
        </.form>
      </div>

      <div class="mt-4 space-y-3" id="thr-runs">
        <article
          :for={entry <- @runs}
          id={"thr-run-#{entry.run.id}"}
          class="card bg-base-200 p-4 space-y-2"
        >
          <p class="flex flex-wrap items-center gap-2">
            <span class="font-semibold">{entry.run.holiday_name} {entry.run.year}</span>
            <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Run.status_label(entry.run.status)}
            </span>
            <span
              :if={entry.run.status == "menunggu_persetujuan"}
              class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              Menunggu pemeriksa
            </span>
            <span class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
              {Run.payment_status_label(entry.run.payment_status)}
            </span>
            <span
              :if={Run.payment_late?(entry.run)}
              class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
            >
              Tanggal bayar lewat H-7
            </span>
          </p>
          <p class="text-sm">
            Hari raya {fmt_date(entry.run.holiday_date)} · tanggal bayar {fmt_date(
              entry.run.payment_date
            )} · {Run.recipient_mode_label(entry.run.recipient_mode)} · pengali {Hris.Thr.Payslip.format_multiplier(
              entry.run.multiplier_bp
            )}x
          </p>
          <p class="text-sm">
            Penerima {entry.totals["recipient_count"]} · belum berhak {entry.totals[
              "not_eligible_count"
            ]} · dikecualikan {entry.totals["excluded_count"]} · incomplete {entry.totals[
              "incomplete_count"
            ]} · total final {rp(entry.totals["final_total"])}
          </p>
          <.link
            navigate={~p"/hr/penggajian/thr/#{entry.run.id}"}
            id={"open-thr-run-#{entry.run.id}"}
            class="btn btn-sm min-h-11"
          >
            Buka
          </.link>
        </article>
        <div :if={@runs == []} id="thr-runs-empty" class="card bg-base-200 p-4">
          <p>Belum ada run THR. Buat run pertama dengan tanggal hari raya dari HR.</p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
