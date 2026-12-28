defmodule HrisWeb.Hr.ThrLive.Show do
  @moduledoc """
  Detail run THR (FR-22 Sprint 23 §4/§9): strip ringkasan,
  peringatan H-7/duplikat setahun/urutan pajak/profil pajak,
  daftar penerima (kartu) + belum berhak + pengecualian,
  koreksi nominal/dasar manual beralasan, tambah manual pasca-PHK,
  ajukan/setujui/tolak/terbitkan maker-checker persis Sprint 22,
  perbandingan run THR terbit sebelumnya, status bayar manual,
  ekspor laporan THR teraudit. Pemeriksa approve-only melihat
  ringkasan/perbandingan/pengecualian/belum berhak tanpa nominal
  per karyawan (pola detail payroll).
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Employees.Employee
  alias Hris.Payroll
  alias Hris.Thr
  alias Hris.Thr.{Payslip, Run, RunApproval}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Thr.get_run(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Run THR tidak ditemukan.")
         |> push_navigate(to: ~p"/hr/penggajian/thr")}

      run ->
        {:ok,
         socket
         |> assign(:page_title, "THR #{run.holiday_name} #{run.year}")
         |> assign(:run_id, run.id)
         |> load()}
    end
  end

  defp load(socket) do
    user = socket.assigns.current_scope.user
    run = Thr.get_run!(socket.assigns.run_id)
    payslips = Thr.list_payslips(run)
    exclusions = Thr.list_exclusions(run)
    excluded_ids = Enum.map(exclusions, & &1.employee_id)

    socket
    |> assign(:run, run)
    |> assign(:payslips, payslips)
    |> assign(
      :recipients,
      Enum.filter(payslips, &(&1.kind == "penerima" and &1.employee_id not in excluded_ids))
    )
    |> assign(:excluded_payslips, Enum.filter(payslips, &(&1.employee_id in excluded_ids)))
    |> assign(:not_eligible, Enum.filter(payslips, &(&1.kind == "belum_berhak")))
    |> assign(:exclusions, exclusions)
    |> assign(:excluded_ids, excluded_ids)
    |> assign(:approvals, Thr.list_approvals(run))
    |> assign(:totals, Thr.run_totals(run))
    |> assign(:comparison, Thr.run_comparison(run))
    |> assign(:duplicate_warnings, Thr.duplicate_year_warnings(run))
    |> assign(:tax_order_warnings, Thr.tax_order_warnings(run))
    |> assign(:without_tax_profile, Thr.recipients_without_tax_profile(run))
    |> assign(:inactive_employees, Thr.list_inactive_employees())
    |> assign(:active_employees, Thr.list_active_employees())
    |> assign(:can_manage, Thr.can_manage?(user))
    |> assign(:can_approve, Thr.can_approve?(user))
    |> assign(:can_publish, Thr.can_publish?(user))
    |> assign(:can_view_detail, Thr.can_view_detail?(user))
    |> assign(:is_maker, Thr.maker?(run, user))
    |> assign(
      :can_export,
      Hris.Authorization.can?(user, "reports.export_payroll")
    )
    |> assign(:today, Attendance.jakarta_today())
    |> assign(:edit_form, edit_form(run))
  end

  defp edit_form(run) do
    to_form(
      %{
        "holiday_key" => run.holiday_key,
        "holiday_name" => run.holiday_name,
        "holiday_date" => Date.to_iso8601(run.holiday_date),
        "payment_date" => Date.to_iso8601(run.payment_date),
        "multiplier" => Payslip.format_multiplier(run.multiplier_bp),
        "recipient_mode" => run.recipient_mode
      },
      as: :thr_run
    )
  end

  defp reload(socket), do: load(socket)

  @impl true
  def handle_event("update_run", %{"thr_run" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    attrs =
      Map.put_new(attrs, "recipient_employee_ids", socket.assigns.run.recipient_employee_ids)

    case Thr.update_run(socket.assigns.run, attrs, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Run THR diperbarui. Generate ulang penerima agar hitungan memakai nilai baru."
         )
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("generate", _params, socket) do
    user = socket.assigns.current_scope.user

    case Thr.generate_payslips(socket.assigns.run, user) do
      {:ok, result} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Generate THR selesai: #{result.generated} penerima, " <>
             "#{result.not_eligible} belum berhak, #{result.incomplete} incomplete" <>
             if(result.manual_kept > 0,
               do: ", #{result.manual_kept} tambah manual dipertahankan",
               else: ""
             ) <> "."
         )
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("add_exclusion", %{"employee_id" => employee_id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.add_exclusion(socket.assigns.run, employee_id, reason, user) do
      {:ok, _exclusion} ->
        {:noreply, socket |> put_flash(:info, "Pengecualian beralasan dicatat.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("remove_exclusion", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    exclusion = Enum.find(socket.assigns.exclusions, &(to_string(&1.id) == id))

    case exclusion && Thr.remove_exclusion(exclusion, user) do
      {:ok, _deleted} ->
        {:noreply, socket |> put_flash(:info, "Pengecualian dicabut.") |> reload()}

      _ ->
        {:noreply, put_flash(socket, :error, "Pengecualian tidak bisa dicabut.")}
    end
  end

  def handle_event(
        "correct_amount",
        %{"payslip_id" => id, "amount" => amount, "reason" => reason},
        socket
      ) do
    user = socket.assigns.current_scope.user
    payslip = find_payslip(socket, id)

    case payslip && Thr.correct_amount(payslip, amount, reason, user) do
      {:ok, _saved} ->
        {:noreply, socket |> put_flash(:info, "Nominal final dikoreksi beralasan.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Slip THR tidak ditemukan.")}
    end
  end

  def handle_event(
        "set_manual_base",
        %{"payslip_id" => id, "amount" => amount, "reason" => reason},
        socket
      ) do
    user = socket.assigns.current_scope.user
    payslip = find_payslip(socket, id)

    case payslip && Thr.set_manual_base(payslip, amount, reason, user) do
      {:ok, _saved} ->
        {:noreply, socket |> put_flash(:info, "Dasar upah manual dicatat beralasan.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Slip THR tidak ditemukan.")}
    end
  end

  def handle_event("add_manual_recipient", %{"manual" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.add_manual_recipient(socket.assigns.run, attrs, user) do
      {:ok, _saved} ->
        {:noreply,
         socket |> put_flash(:info, "Penerima tambah manual pasca-PHK dicatat.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("remove_manual_recipient", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    payslip = find_payslip(socket, id)

    case payslip && Thr.remove_manual_recipient(payslip, user) do
      {:ok, _deleted} ->
        {:noreply, socket |> put_flash(:info, "Baris tambah manual dihapus.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Slip THR tidak ditemukan.")}
    end
  end

  def handle_event("submit_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Thr.submit_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(:info, "Run THR diajukan. Edit terkunci sampai pemeriksa memutuskan.")
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("withdraw_run", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.withdraw_run(socket.assigns.run, user, blank_to_nil(reason)) do
      {:ok, _run} ->
        {:noreply,
         socket |> put_flash(:info, "Pengajuan THR ditarik kembali ke draf.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("approve_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Thr.approve_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(:info, "Run THR disetujui. Penyetuju tidak menerbitkan.")
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("reject_run", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.reject_run(socket.assigns.run, user, reason) do
      {:ok, _run} ->
        {:noreply,
         socket |> put_flash(:info, "Run THR ditolak beralasan, kembali draf.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("publish_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Thr.publish_run(socket.assigns.run, user) do
      {:ok, _run} ->
        warnings = socket.assigns.tax_order_warnings

        message =
          "Run THR terbit. Slip THR terlihat karyawan; PPh 21 masuk bruto " <>
            "payroll bulan tanggal bayar." <>
            if(warnings != [],
              do: " Peringatan urutan pajak: #{Enum.join(warnings, " ")}",
              else: ""
            )

        {:noreply, socket |> put_flash(:info, message) |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("mark_paid", %{"paid_on" => paid_on, "payment_note" => note}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.mark_paid(socket.assigns.run, %{"paid_on" => paid_on, "payment_note" => note}, user) do
      {:ok, _run} ->
        {:noreply, socket |> put_flash(:info, "Run THR ditandai terbayar.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("cancel_paid", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Thr.cancel_paid(socket.assigns.run, reason, user) do
      {:ok, _run} ->
        {:noreply, socket |> put_flash(:info, "Tanda terbayar dibatalkan beralasan.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp find_payslip(socket, id) do
    Enum.find(socket.assigns.payslips, &(to_string(&1.id) == to_string(id)))
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin untuk tindakan ini."
  defp error_message(:published), do: "Run THR sudah terbit dan tidak bisa diubah."
  defp error_message(:locked), do: "Run THR terkunci edit sesudah diajukan."
  defp error_message(:not_submitted), do: "Run THR tidak sedang menunggu persetujuan."
  defp error_message(:not_approved), do: "Run THR belum disetujui pemeriksa."
  defp error_message(:no_recipients), do: "Belum ada penerima THR. Generate penerima dulu."

  defp error_message(:incomplete_payslips),
    do:
      "Masih ada slip THR incomplete tanpa dasar upah. Lengkapi dasar manual " <>
        "beralasan atau kecualikan beralasan dulu."

  defp error_message(:maker_cannot_approve),
    do: "Maker tidak bisa menyetujui/menolak run THR sendiri."

  defp error_message(:approver_cannot_publish),
    do: "Penyetuju tidak bisa menerbitkan run THR yang sama."

  defp error_message(:totals_changed),
    do: "Total run berubah sesudah persetujuan. Ajukan ulang untuk persetujuan baru."

  defp error_message(:reason_required), do: "Alasan wajib diisi (minimal 3 karakter)."
  defp error_message(:invalid_amount), do: "Nominal tidak valid (rupiah bulat ≥ 0)."
  defp error_message(:not_recipient), do: "Baris ini bukan penerima THR."
  defp error_message(:employee_not_found), do: "Karyawan tidak ditemukan."

  defp error_message(:employee_still_active),
    do: "Karyawan masih aktif; tambah manual hanya nonaktif."

  defp error_message(:end_date_required), do: "Tanggal akhir kerja wajib diisi."

  defp error_message(:ended_before_window),
    do: "Hubungan kerja berakhir sebelum 30 hari menjelang hari raya."

  defp error_message(:not_eligible_yet),
    do: "Masa kerja sampai tanggal akhir kerja <1 bulan, belum berhak THR."

  defp error_message(:already_added), do: "Karyawan sudah ditambah manual di run ini."
  defp error_message(:not_manual), do: "Baris ini bukan tambah manual."
  defp error_message(:not_published), do: "Run THR belum terbit."
  defp error_message(:already_paid), do: "Run THR sudah ditandai terbayar."
  defp error_message(:not_paid), do: "Run THR belum ditandai terbayar."

  defp error_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp error_message(other), do: "Tindakan gagal: #{inspect(other)}"

  defp fmt_date(nil), do: "-"
  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rp(nil), do: "-"
  defp rp(amount), do: Payroll.format_rupiah(amount)

  defp comparison_label("recipient_count"), do: "Jumlah penerima"
  defp comparison_label("not_eligible_count"), do: "Belum berhak"
  defp comparison_label("excluded_count"), do: "Dikecualikan"
  defp comparison_label("manual_addition_count"), do: "Tambah manual"
  defp comparison_label("incomplete_count"), do: "Incomplete"
  defp comparison_label("corrected_count"), do: "Dikoreksi"
  defp comparison_label("calculated_total"), do: "Total hitungan"
  defp comparison_label("final_total"), do: "Total final"
  defp comparison_label(other), do: other

  defp money_key?(key), do: key in ["calculated_total", "final_total"]

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian/thr">
      <.header>
        THR {@run.holiday_name} {@run.year}
        <:subtitle>
          Hari raya {fmt_date(@run.holiday_date)} · tanggal bayar {fmt_date(@run.payment_date)} · {Run.recipient_mode_label(
            @run.recipient_mode
          )} · pengali {Payslip.format_multiplier(@run.multiplier_bp)}x
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian/thr"} class="btn btn-outline">Daftar THR</.link>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-thr"
            report="thr"
            params={%{"thr_run_id" => @run.id}}
            datasets={[
              {"karyawan", "Penerima THR"},
              {"ringkasan", "Ringkasan run"},
              {"belum_berhak", "Belum berhak & pengecualian"}
            ]}
            pdf_note="PDF hanya ringkasan run; rincian per karyawan di CSV/XLSX."
          />
        </:actions>
      </.header>

      <div id="thr-summary-strip" class="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <div class="card bg-base-200 p-4">
          <p class="text-sm opacity-70">Status</p>
          <p class="font-semibold">{Run.status_label(@run.status)}</p>
          <span
            :if={@run.status == "menunggu_persetujuan"}
            class="badge badge-warning mt-1 whitespace-nowrap"
          >
            Menunggu pemeriksa
          </span>
        </div>
        <div class="card bg-base-200 p-4">
          <p class="text-sm opacity-70">Penerima</p>
          <p class="text-2xl font-bold">{@totals["recipient_count"]}</p>
          <p class="text-sm">
            belum berhak {@totals["not_eligible_count"]} · dikecualikan {@totals["excluded_count"]}
          </p>
        </div>
        <div class="card bg-base-200 p-4">
          <p class="text-sm opacity-70">Total final</p>
          <p class="text-2xl font-bold tabular-nums">{rp(@totals["final_total"])}</p>
          <p class="text-sm">hitungan {rp(@totals["calculated_total"])}</p>
        </div>
        <div class="card bg-base-200 p-4">
          <p class="text-sm opacity-70">Status bayar</p>
          <p class="font-semibold">{Run.payment_status_label(@run.payment_status)}</p>
          <p :if={@run.paid_on} class="text-sm">dibayar {fmt_date(@run.paid_on)}</p>
        </div>
      </div>

      <div id="thr-warnings" class="mt-4 space-y-2">
        <p
          :if={Run.payment_late?(@run)}
          id="thr-payment-late-warning"
          class="alert alert-error"
        >
          Tanggal bayar {fmt_date(@run.payment_date)} lewat H-7 hari raya
          ({fmt_date(Run.payment_deadline(@run))}). THR wajib dibayar paling lambat
          7 hari sebelum hari raya (Permenaker 6/2016 Pasal 5).
        </p>
        <p
          :for={warning <- @duplicate_warnings}
          id={"thr-duplicate-warning-#{warning.employee.id}"}
          class="alert alert-warning"
        >
          {warning.message}
        </p>
        <p
          :for={warning <- @tax_order_warnings}
          id="thr-tax-order-warning"
          class="alert alert-warning"
        >
          {warning}
        </p>
        <p
          :if={@without_tax_profile != []}
          id="thr-without-tax-profile"
          class="alert alert-warning"
        >
          Penerima THR tanpa profil pajak tahun {@run.payment_date.year}: {Enum.map_join(
            @without_tax_profile,
            ", ",
            & &1.name
          )}. Slip THR tetap bisa terbit; payroll bulan pembayaran incomplete
          sampai profil pajak dilengkapi.
        </p>
        <p :if={@totals["incomplete_count"] > 0} id="thr-incomplete-warning" class="alert alert-error">
          {@totals["incomplete_count"]} slip THR incomplete tanpa dasar upah —
          run tidak bisa diajukan sampai dilengkapi (dasar manual beralasan)
          atau dikecualikan beralasan.
        </p>
      </div>

      <section id="thr-actions" class="card bg-base-200 mt-4 p-4 space-y-3">
        <p class="font-semibold">Tindakan run</p>
        <div class="flex flex-wrap items-end gap-2">
          <button
            :if={@run.status == "draft" && @can_manage}
            id="generate-thr"
            phx-click="generate"
            class="btn btn-primary min-h-11"
          >
            Generate Penerima
          </button>
          <button
            :if={@run.status == "draft" && @can_manage}
            id="submit-thr"
            phx-click="submit_run"
            class="btn btn-outline min-h-11"
          >
            Ajukan Persetujuan
          </button>
          <button
            :if={@run.status == "menunggu_persetujuan" && @can_approve && not @is_maker}
            id="approve-thr"
            phx-click="approve_run"
            class="btn btn-primary min-h-11"
          >
            Setujui
          </button>
          <button
            :if={
              @run.status == "disetujui" && @can_publish &&
                @run.approved_by_id != @current_scope.user.id
            }
            id="publish-thr"
            phx-click="publish_run"
            class="btn btn-primary min-h-11"
          >
            Terbitkan
          </button>
        </div>
        <p :if={@run.status == "menunggu_persetujuan" && @is_maker} class="text-sm opacity-70">
          Anda maker run ini: persetujuan harus dari pemeriksa lain
          (payroll.approve), maker tidak bisa menyetujui sendiri.
        </p>
        <p
          :if={@run.status == "disetujui" && @run.approved_by_id == @current_scope.user.id}
          class="text-sm opacity-70"
        >
          Anda penyetuju run ini: penerbitan harus oleh orang lain (payroll.publish).
        </p>
        <.form
          :if={@run.status == "menunggu_persetujuan" && @can_manage}
          for={%{}}
          id="withdraw-thr-form"
          phx-submit="withdraw_run"
          class="flex flex-wrap items-end gap-2"
        >
          <label class="form-control">
            <span class="label-text">Alasan menarik (opsional)</span>
            <input type="text" name="reason" class="input input-bordered min-h-11" />
          </label>
          <.button id="withdraw-thr" class="btn-outline">Tarik ke Draf</.button>
        </.form>
        <.form
          :if={@run.status == "menunggu_persetujuan" && @can_approve && not @is_maker}
          for={%{}}
          id="reject-thr-form"
          phx-submit="reject_run"
          class="flex flex-wrap items-end gap-2"
        >
          <label class="form-control">
            <span class="label-text">Alasan penolakan (wajib)</span>
            <input type="text" name="reason" class="input input-bordered min-h-11" required />
          </label>
          <.button id="reject-thr" class="btn-error">Tolak Beralasan</.button>
        </.form>

        <div :if={@run.status == "published"} id="thr-payment" class="border-t border-base-300 pt-3">
          <p class="font-semibold">Status bayar manual</p>
          <p class="text-sm opacity-70">
            Pembayaran transfer/tunai di luar sistem dicatat di sini; slip THR
            tidak berubah oleh status bayar.
          </p>
          <.form
            :if={@run.payment_status == "belum_dibayar" && @can_manage}
            for={%{}}
            id="mark-thr-paid-form"
            phx-submit="mark_paid"
            class="mt-2 flex flex-wrap items-end gap-2"
          >
            <label class="form-control">
              <span class="label-text">Tanggal bayar aktual</span>
              <input
                type="date"
                name="paid_on"
                value={Date.to_iso8601(@run.payment_date)}
                class="input input-bordered min-h-11"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Catatan</span>
              <input type="text" name="payment_note" class="input input-bordered min-h-11" />
            </label>
            <.button id="mark-thr-paid">Tandai Terbayar</.button>
          </.form>
          <div :if={@run.payment_status == "terbayar"} class="mt-2 space-y-2">
            <p class="text-sm">
              Terbayar {fmt_date(@run.paid_on)}<span :if={@run.payment_note}> · {@run.payment_note}</span>
            </p>
            <.form
              :if={@can_manage}
              for={%{}}
              id="cancel-thr-paid-form"
              phx-submit="cancel_paid"
              class="flex flex-wrap items-end gap-2"
            >
              <label class="form-control">
                <span class="label-text">Alasan batal tanda terbayar (wajib)</span>
                <input type="text" name="reason" class="input input-bordered min-h-11" required />
              </label>
              <.button id="cancel-thr-paid" class="btn-outline">Batalkan Tanda Terbayar</.button>
            </.form>
          </div>
        </div>
      </section>

      <section
        :if={@run.status == "draft" && @can_manage}
        id="edit-thr-run-card"
        class="card bg-base-200 mt-4 p-4 space-y-3"
      >
        <p class="font-semibold">Ubah run draf</p>
        <.form
          for={@edit_form}
          id="edit-thr-run-form"
          phx-submit="update_run"
          class="grid gap-3 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text">Hari raya</span>
            <select name="thr_run[holiday_key]" class="select select-bordered min-h-11">
              <option
                :for={key <- Run.holiday_keys()}
                value={key}
                selected={key == @run.holiday_key}
              >
                {Run.holiday_label(key)}
              </option>
            </select>
          </label>
          <.input field={@edit_form[:holiday_name]} type="text" label="Nama hari raya" />
          <.input field={@edit_form[:holiday_date]} type="date" label="Tanggal hari raya" />
          <.input field={@edit_form[:payment_date]} type="date" label="Tanggal bayar" />
          <.input field={@edit_form[:multiplier]} type="text" label="Pengali THR" />
          <label class="form-control">
            <span class="label-text">Kelompok penerima</span>
            <select name="thr_run[recipient_mode]" class="select select-bordered min-h-11">
              <option value="semua" selected={@run.recipient_mode == "semua"}>
                Semua karyawan aktif
              </option>
              <option value="daftar" selected={@run.recipient_mode == "daftar"}>
                Daftar terpilih (dari pembuatan run)
              </option>
            </select>
          </label>
          <.button id="update-thr-run" class="sm:col-span-2">Simpan Perubahan</.button>
        </.form>
      </section>

      <section id="thr-comparison" class="card bg-base-200 mt-4 p-4 space-y-2">
        <p class="font-semibold">Perbandingan run THR terbit sebelumnya</p>
        <p :if={is_nil(@comparison.previous_run)} id="thr-comparison-empty" class="text-sm">
          Belum ada run THR terbit sebelumnya untuk dibandingkan.
        </p>
        <div :if={@comparison.previous_run}>
          <p class="text-sm">
            Dibandingkan dengan {@comparison.previous_run.holiday_name} {@comparison.previous_run.year} (hari raya {fmt_date(
              @comparison.previous_run.holiday_date
            )}).
          </p>
          <div class="overflow-x-auto">
            <table class="table" id="thr-comparison-table">
              <thead>
                <tr>
                  <th>Total</th><th>Run ini</th><th>Sebelumnya</th><th>Selisih</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={{key, value} <- @comparison.current}>
                  <td>{comparison_label(key)}</td>
                  <td class="tabular-nums">{if money_key?(key), do: rp(value), else: value}</td>
                  <td class="tabular-nums">
                    {if money_key?(key),
                      do: rp(@comparison.previous[key] || 0),
                      else: @comparison.previous[key] || 0}
                  </td>
                  <td class="tabular-nums">
                    {if money_key?(key),
                      do: rp(@comparison.diffs[key].diff),
                      else: @comparison.diffs[key].diff}
                    <span :if={@comparison.diffs[key].percent}>
                      ({@comparison.diffs[key].percent}%)
                    </span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <ul
            :if={@can_view_detail && @comparison.employee_changes != []}
            id="thr-employee-changes"
            class="list-disc ps-5 text-sm"
          >
            <li :for={change <- Enum.take(@comparison.employee_changes, 10)}>
              {change.employee.name}: {rp(change.old_amount)} → {rp(change.new_amount)} (selisih {rp(
                change.diff
              )})
            </li>
          </ul>
        </div>
      </section>

      <section id="thr-recipients" class="mt-4 space-y-3">
        <h2 class="text-lg font-semibold">Penerima THR ({length(@recipients)})</h2>
        <p :if={not @can_view_detail} id="thr-detail-hidden" class="text-sm opacity-70">
          Rincian nominal per karyawan hanya untuk payroll.view/manage;
          pemeriksa melihat ringkasan, perbandingan, pengecualian, dan belum berhak.
        </p>
        <div :if={@can_view_detail} class="space-y-3">
          <article
            :for={slip <- @recipients}
            id={"thr-payslip-#{slip.id}"}
            class="card bg-base-200 p-4 space-y-2"
          >
            <p class="flex flex-wrap items-center gap-2">
              <span class="font-semibold">{slip.employee.name}</span>
              <span class="badge badge-ghost h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                {Employee.status_label(slip.employee_status)}
              </span>
              <span
                :if={slip.incomplete}
                class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Incomplete
              </span>
              <span
                :if={slip.manual_addition}
                class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Tambah manual pasca-PHK
              </span>
              <span
                :if={slip.amount_corrected}
                class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Dikoreksi
              </span>
            </p>
            <p class="text-sm">{Payslip.formula_label(slip, @run.multiplier_bp)}</p>
            <dl class="grid grid-cols-2 gap-2 text-sm lg:grid-cols-4">
              <div>
                <dt class="opacity-70">Dasar upah sebulan</dt>
                <dd class="tabular-nums">{rp(slip.wage_base_amount)}</dd>
                <dd class="opacity-70">{Payslip.wage_base_source_label(slip.wage_base_source)}</dd>
              </div>
              <div>
                <dt class="opacity-70">Hitungan sistem</dt>
                <dd class="tabular-nums">{rp(slip.calculated_amount)}</dd>
              </div>
              <div>
                <dt class="opacity-70">Nominal final</dt>
                <dd class="font-bold tabular-nums">{rp(slip.final_amount)}</dd>
              </div>
              <div>
                <dt class="opacity-70">Tanggal masuk</dt>
                <dd>{fmt_date(slip.hire_date)}</dd>
              </div>
            </dl>
            <p :if={slip.basic_salary_snapshot} class="text-sm">
              Snapshot pokok {rp(slip.basic_salary_snapshot)} + tunjangan {rp(slip.allowance_snapshot)}
            </p>
            <p :if={slip.average_months} class="text-sm">
              Rata-rata {slip.average_months} bulan slip terbit<span :if={
                slip.average_months_without_slip > 0
              }>, {slip.average_months_without_slip} bulan tanpa slip dihitung 0</span>: {Enum.map_join(
                Enum.sort(slip.average_detail),
                ", ",
                fn {month, amount} ->
                  "#{month}: #{if amount, do: rp(amount), else: "tanpa slip (0)"}"
                end
              )}
            </p>
            <p :for={warning <- slip.warnings} class="text-sm font-medium text-error">
              {warning}
            </p>
            <p :if={slip.correction_reason} class="text-sm">
              Alasan koreksi: {slip.correction_reason}
            </p>
            <p :if={slip.manual_base_reason} class="text-sm">
              Dasar manual: {rp(slip.manual_base_amount)} — {slip.manual_base_reason}
            </p>
            <p :if={slip.manual_addition} class="text-sm">
              Akhir kerja {fmt_date(slip.employment_end_date)} · {slip.addition_reason}
              <br />{slip.basis_note}
            </p>
            <ul :if={slip.corrections != []} class="list-disc ps-5 text-sm opacity-80">
              <li :for={correction <- slip.corrections}>
                {Hris.Thr.Correction.field_label(correction.field)}: {rp(correction.old_value)} → {rp(
                  correction.new_value
                )} — {correction.reason}
              </li>
            </ul>
            <div
              :if={@run.status == "draft" && @can_manage}
              class="grid gap-2 border-t border-base-300 pt-3 lg:grid-cols-2"
            >
              <.form
                for={%{}}
                id={"correct-thr-form-#{slip.id}"}
                phx-submit="correct_amount"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="payslip_id" value={slip.id} />
                <label class="form-control">
                  <span class="label-text">Koreksi nominal final</span>
                  <input
                    type="number"
                    name="amount"
                    min="0"
                    value={slip.final_amount}
                    class="input input-bordered min-h-11"
                  />
                </label>
                <label class="form-control">
                  <span class="label-text">Alasan (wajib)</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" required />
                </label>
                <.button id={"correct-thr-#{slip.id}"} class="btn-outline">Koreksi</.button>
              </.form>
              <.form
                for={%{}}
                id={"manual-base-thr-form-#{slip.id}"}
                phx-submit="set_manual_base"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="payslip_id" value={slip.id} />
                <label class="form-control">
                  <span class="label-text">Dasar upah manual</span>
                  <input
                    type="number"
                    name="amount"
                    min="0"
                    class="input input-bordered min-h-11"
                  />
                </label>
                <label class="form-control">
                  <span class="label-text">Alasan (wajib)</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" required />
                </label>
                <.button id={"manual-base-thr-#{slip.id}"} class="btn-outline">
                  Isi Dasar Manual
                </.button>
              </.form>
              <button
                :if={slip.manual_addition}
                id={"remove-manual-thr-#{slip.id}"}
                phx-click="remove_manual_recipient"
                phx-value-id={slip.id}
                class="btn btn-ghost btn-sm min-h-11"
              >
                Hapus baris tambah manual
              </button>
            </div>
          </article>
          <p :if={@recipients == []} id="thr-recipients-empty" class="card bg-base-200 p-4">
            Belum ada penerima. Generate penerima pada run draf.
          </p>
        </div>
      </section>

      <section id="thr-not-eligible" class="card bg-base-200 mt-4 p-4 space-y-2">
        <p class="font-semibold">Belum berhak ({length(@not_eligible)})</p>
        <p class="text-sm opacity-70">
          Masa kerja &lt;1 bulan pada tanggal hari raya: tampil untuk pemeriksa,
          tidak dibuatkan slip THR yang dibayar.
        </p>
        <ul class="space-y-1 text-sm">
          <li :for={slip <- @not_eligible} id={"thr-not-eligible-#{slip.id}"}>
            {slip.employee.name} ({slip.employee.employee_code}) — masa kerja {slip.service_months} bulan<span :if={
              slip.warnings != []
            }> · {Enum.join(slip.warnings, "; ")}</span>
          </li>
          <li :if={@not_eligible == []}>Tidak ada karyawan belum berhak di kelompok penerima.</li>
        </ul>
      </section>

      <section id="thr-exclusions" class="card bg-base-200 mt-4 p-4 space-y-3">
        <p class="font-semibold">Pengecualian penerima ({length(@exclusions)})</p>
        <ul class="space-y-2 text-sm">
          <li
            :for={exclusion <- @exclusions}
            id={"thr-exclusion-#{exclusion.id}"}
            class="flex flex-wrap items-center gap-2"
          >
            <span>
              {exclusion.employee.name} — {exclusion.reason}
            </span>
            <button
              :if={@run.status == "draft" && @can_manage}
              id={"remove-thr-exclusion-#{exclusion.id}"}
              phx-click="remove_exclusion"
              phx-value-id={exclusion.id}
              class="btn btn-ghost btn-sm min-h-11"
            >
              Cabut
            </button>
          </li>
          <li :if={@exclusions == []}>Belum ada pengecualian.</li>
        </ul>
        <.form
          :if={@run.status == "draft" && @can_manage}
          for={%{}}
          id="add-thr-exclusion-form"
          phx-submit="add_exclusion"
          class="flex flex-wrap items-end gap-2 border-t border-base-300 pt-3"
        >
          <label class="form-control">
            <span class="label-text">Karyawan dikecualikan</span>
            <select name="employee_id" class="select select-bordered min-h-11" required>
              <option value="">Pilih karyawan</option>
              <option
                :for={employee <- @active_employees}
                :if={employee.id not in @excluded_ids}
                value={employee.id}
              >
                {employee.name} ({employee.employee_code})
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Alasan (wajib, terlihat pemeriksa)</span>
            <input
              type="text"
              name="reason"
              class="input input-bordered min-h-11"
              placeholder="mis. hari rayanya berbeda"
              required
            />
          </label>
          <.button id="add-thr-exclusion" class="btn-outline">Kecualikan Beralasan</.button>
        </.form>
      </section>

      <section
        :if={@run.status == "draft" && @can_manage}
        id="thr-manual-addition"
        class="card bg-base-200 mt-4 p-4 space-y-3"
      >
        <p class="font-semibold">Tambah manual pasca-PHK</p>
        <p class="text-sm opacity-70">
          Karyawan nonaktif yang hubungan kerjanya berakhir terhitung sejak
          30 hari sebelum hari raya tetap berhak (Permenaker 6/2016 Pasal 7).
          Perlakuan resign/PKWT berakhir konfirmasi HR/ahli — catat dasarnya.
        </p>
        <.form
          for={%{}}
          id="add-manual-thr-form"
          phx-submit="add_manual_recipient"
          class="grid gap-3 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text">Karyawan nonaktif</span>
            <select name="manual[employee_id]" class="select select-bordered min-h-11" required>
              <option value="">Pilih karyawan nonaktif</option>
              <option :for={entry <- @inactive_employees} value={entry.employee.id}>
                {entry.employee.name} ({entry.employee.employee_code})<span :if={entry.offboarding}>
                  · {Hris.Offboarding.EmployeeOffboarding.exit_type_label(entry.offboarding.exit_type)}
                  {fmt_date(entry.offboarding.effective_on)}
                </span>
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Tanggal akhir kerja</span>
            <input
              type="date"
              name="manual[employment_end_date]"
              class="input input-bordered min-h-11"
              required
            />
          </label>
          <label class="form-control">
            <span class="label-text">Alasan (wajib)</span>
            <input type="text" name="manual[reason]" class="input input-bordered min-h-11" required />
          </label>
          <label class="form-control">
            <span class="label-text">Penanda dasar (kosong = dari offboarding)</span>
            <input type="text" name="manual[basis_note]" class="input input-bordered min-h-11" />
          </label>
          <.button id="add-manual-thr" class="sm:col-span-2">Tambah Manual Beralasan</.button>
        </.form>
      </section>

      <section id="thr-approvals" class="card bg-base-200 mt-4 p-4 space-y-2">
        <p class="font-semibold">Riwayat persetujuan & pembayaran</p>
        <ul class="space-y-1 text-sm">
          <li :for={approval <- @approvals} id={"thr-approval-#{approval.id}"}>
            {RunApproval.event_label(approval.event)}
            <span :if={approval.actor}>oleh {approval.actor.email}</span>
            <span class="opacity-70">
              {Calendar.strftime(approval.inserted_at, "%d/%m/%Y %H:%M")} UTC
            </span>
            <span :if={approval.reason}>— {approval.reason}</span>
            <span :if={approval.totals} class="opacity-70">
              (total final {rp(approval.totals["final_total"] || 0)},
              penerima {approval.totals["recipient_count"] || 0})
            </span>
          </li>
          <li :if={@approvals == []}>Belum ada riwayat.</li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
