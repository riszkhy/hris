defmodule HrisWeb.Hr.PayrollLive.Show do
  @moduledoc """
  Detail periode payroll (FR-07 + Sprint 22 FR-20 maker-checker).

  Izin: payroll.view melihat rincian slip; payroll.approve saja
  hanya snapshot total + perbandingan + penanda pemeriksa (tanpa
  rincian slip). Generate/koreksi/penyesuaian/ajukan/tarik
  payroll.manage (hanya draf, terkunci sesudah diajukan),
  setujui/tolak payroll.approve (maker tidak bisa menyetujui
  sendiri), terbitkan payroll.publish hanya dari disetujui dan
  bukan penyetuju yang sama. Penyesuaian bernama bertahan
  generate ulang; generate ulang memperingatkan koreksi komponen
  yang hilang. Koreksi komponen wajib alasan semua field.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents
  import HrisWeb.TaxComponents

  alias Hris.Employees
  alias Hris.Employees.Employee
  alias Hris.Payroll
  alias Hris.Payroll.{Adjustment, Payslip, Run, RunApproval}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Detail Penggajian")
     |> assign(:selected_payslip_id, nil)
     |> assign(:editing_adjustment_id, nil)
     |> assign(:departments, Employees.list_departments())
     |> assign(:export_department_id, "")
     |> load(id)}
  end

  defp load(socket, id) do
    run = Payroll.get_run!(id)
    user = socket.assigns.current_scope.user

    selected =
      Enum.find(
        run.payslips,
        &(to_string(&1.id) == to_string(socket.assigns.selected_payslip_id))
      )

    adjustments = Payroll.list_adjustments(run, include_deleted: true)
    active_adjustments = Enum.reject(adjustments, & &1.deleted_at)

    socket
    |> assign(:run, run)
    |> assign(:can_view_slips, Hris.Authorization.can?(user, "payroll.view"))
    |> assign(:can_manage, Hris.Authorization.can?(user, "payroll.manage"))
    |> assign(:can_approve, Hris.Authorization.can?(user, "payroll.approve"))
    |> assign(:can_publish, Hris.Authorization.can?(user, "payroll.publish"))
    |> assign(:is_maker, Payroll.maker?(run, user))
    |> assign(:missing, Payroll.missing_config_employees(run))
    |> assign(:exclusions, Payroll.list_run_exclusions(run))
    |> assign(:adjustments, adjustments)
    |> assign(:active_adjustments, active_adjustments)
    |> assign(:adjustments_without_slip, Payroll.adjustments_without_slip(run))
    |> assign(:approvals, Payroll.list_run_approvals(run))
    |> assign(:comparison, Payroll.run_comparison(run))
    |> assign(:impact, Payroll.overtime_impact(run.period_start, run.period_end))
    |> assign(:rates_changed, Payroll.rates_changed_since_generate?(run))
    |> assign(:draft_corrections_count, Payroll.draft_corrections_count(run))
    |> assign(:later_adjustments, Payroll.adjustments_from_later_runs(run))
    |> assign(:employees, Employees.list_employees())
    |> assign(
      :tax_completeness,
      if(Payroll.can_tax?(user), do: Payroll.tax_completeness(run.payday_date.year))
    )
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
    |> assign(:adjustment_form, adjustment_form(socket, active_adjustments))
    # Batas 50% Pasal 65 (FR-25): laporan per slip, tampil
    # capped/over; definisi bruto [konfirmasi HR/ahli].
    |> assign(:pasal63_report, Payroll.pasal63_report(run))
  end

  defp adjustment_form(socket, active_adjustments) do
    editing =
      Enum.find(
        active_adjustments,
        &(to_string(&1.id) == to_string(socket.assigns.editing_adjustment_id))
      )

    values =
      if editing do
        %{
          "employee_id" => editing.employee_id,
          "label" => editing.label,
          "category" => editing.category,
          "kind" => editing.kind,
          "amount" => editing.amount,
          "taxable" => to_string(editing.taxable),
          "pasal63" => if(is_nil(editing.pasal63), do: "", else: to_string(editing.pasal63)),
          "reason" => editing.reason,
          "source_payday_date" =>
            editing.source_payday_date && Date.to_iso8601(editing.source_payday_date)
        }
      else
        %{"category" => "rapel", "kind" => "penambah", "taxable" => "", "pasal63" => ""}
      end

    to_form(values, as: :adjustment)
  end

  defp reload(socket), do: load(socket, socket.assigns.run.id)

  @impl true
  def handle_event("generate", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.generate_payslips(socket.assigns.run, user) do
      {:ok, %{generated: generated, incomplete: incomplete, missing: missing} = result} ->
        message =
          "#{generated} slip draf dibuat" <>
            if(incomplete > 0, do: ", #{incomplete} incomplete", else: "") <>
            if(missing != [],
              do: ", #{length(missing)} karyawan konfigurasi belum lengkap",
              else: ""
            ) <>
            if(result.adjustments_kept > 0,
              do: ". #{result.adjustments_kept} penyesuaian bernama dipertahankan",
              else: ""
            ) <>
            if(Map.get(result, :thr_adjustments_created, 0) > 0,
              do:
                ". #{result.thr_adjustments_created} baris THR terbit masuk " <>
                  "bruto masa pajak bulan ini",
              else: ""
            ) <>
            if(Map.get(result, :reimbursement_adjustments_created, 0) > 0,
              do:
                ". #{result.reimbursement_adjustments_created} klaim reimbursement " <>
                  "disetujui masuk slip",
              else: ""
            ) <>
            if(Map.get(result, :loan_installments_created, 0) > 0,
              do: ". #{result.loan_installments_created} cicilan kasbon masuk slip",
              else: ""
            ) <>
            if(Map.get(result, :loan_installments_capped, 0) > 0,
              do: ". #{result.loan_installments_capped} cicilan dikurangi batas 50% Pasal 65",
              else: ""
            ) <> "."

        {:noreply, socket |> put_flash(:info, message) |> reload()}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Run sudah terbit dan tidak bisa digenerate ulang.")}

      {:error, :locked} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Run terkunci sesudah diajukan; pemeriksa harus menolak atau pengaju menariknya dulu."
         )}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("delete_draft_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.delete_draft_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Run draf dihapus. Klaim reimbursement + cicilan kasbon di dalamnya kembali menunggu run berikutnya."
         )
         |> push_navigate(to: ~p"/hr/penggajian")}

      {:error, :not_draft} ->
        {:noreply, put_flash(socket, :error, "Hanya run draf yang bisa dihapus.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("submit_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.submit_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Run diajukan. Pemegang payroll.approve dikabari; run terkunci edit."
         )
         |> reload()}

      {:error, :no_payslips} ->
        {:noreply, put_flash(socket, :error, "Belum ada slip. Generate dulu.")}

      {:error, :incomplete_payslips} ->
        {:noreply, put_flash(socket, :error, "Masih ada slip incomplete, belum bisa diajukan.")}

      {:error, {:missing_config_employees, missing}} ->
        names = Enum.map_join(missing, ", ", & &1.employee.name)

        {:noreply,
         put_flash(
           socket,
           :error,
           "Karyawan aktif tanpa slip belum diputuskan: #{names}. Lengkapi konfigurasi atau catat keputusan melewatkan beralasan."
         )}

      {:error, :adjustments_without_slip} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Ada penyesuaian tanpa slip. Buat slipnya (lengkapi konfigurasi + generate) atau tarik penyesuaiannya."
         )}

      {:error, {:thr_not_included, pending}} ->
        names =
          pending
          |> Enum.map(& &1.employee.name)
          |> Enum.uniq()
          |> Enum.join(", ")

        {:noreply,
         put_flash(
           socket,
           :error,
           "THR terbit bulan ini belum masuk bruto payroll: #{names}. " <>
             "Generate ulang slip agar baris THR masuk, baru ajukan."
         )}

      {:error, {:reimbursement_not_included, pending}} ->
        names =
          pending
          |> Enum.map(& &1.employee.name)
          |> Enum.uniq()
          |> Enum.join(", ")

        {:noreply,
         put_flash(
           socket,
           :error,
           "Klaim reimbursement disetujui belum masuk slip: #{names}. " <>
             "Generate ulang slip agar baris reimbursement masuk, baru ajukan."
         )}

      {:error, {:loan_not_included, pending}} ->
        names =
          pending
          |> Enum.map(& &1.employee.name)
          |> Enum.uniq()
          |> Enum.join(", ")

        {:noreply,
         put_flash(
           socket,
           :error,
           "Cicilan kasbon jatuh tempo belum masuk slip: #{names}. " <>
             "Generate ulang slip agar cicilan masuk, baru ajukan."
         )}

      {:error, {:pasal63_over_limit, entries}} ->
        names = Enum.map_join(entries, ", ", & &1.employee.name)

        {:noreply,
         put_flash(
           socket,
           :error,
           "Potongan Pasal 63 non-kasbon saja melewati 50% pembayaran upah " <>
             "(Pasal 65): #{names}. Kecilkan/tandai bukan Pasal 63 beralasan, baru ajukan."
         )}

      {:error, :locked} ->
        {:noreply, put_flash(socket, :error, "Run sudah diajukan/disetujui.")}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Run sudah terbit.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("withdraw_run", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.withdraw_run(socket.assigns.run, user, blank_to_nil(reason)) do
      {:ok, _run} ->
        {:noreply, socket |> put_flash(:info, "Pengajuan ditarik, run kembali draf.") |> reload()}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menarik pengajuan gagal.")}
    end
  end

  def handle_event("approve_run", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.approve_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply,
         socket
         |> put_flash(:info, "Run disetujui. Snapshot total terkunci; penerbit bukan penyetuju.")
         |> reload()}

      {:error, :maker_cannot_approve} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Anda maker run ini (pembuat/penyunting terakhir) dan tidak bisa menyetujui sendiri. Minta pemeriksa lain."
         )}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin payroll.approve.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menyetujui run gagal.")}
    end
  end

  def handle_event("reject_run", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.reject_run(socket.assigns.run, user, reason) do
      {:ok, _run} ->
        {:noreply,
         socket |> put_flash(:info, "Run ditolak beralasan dan kembali draf.") |> reload()}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "Alasan penolakan wajib diisi.")}

      {:error, :maker_cannot_approve} ->
        {:noreply, put_flash(socket, :error, "Maker tidak bisa memeriksa run sendiri.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin payroll.approve.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menolak run gagal.")}
    end
  end

  def handle_event("publish", _params, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.publish_run(socket.assigns.run, user) do
      {:ok, _run} ->
        {:noreply, socket |> put_flash(:info, "Slip gaji diterbitkan.") |> reload()}

      {:error, :not_approved} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Run belum disetujui pemeriksa. Ajukan dulu, pemeriksa menyetujui, baru terbitkan."
         )}

      {:error, :approver_cannot_publish} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Penyetuju tidak menerbitkan. Minta pemegang payroll.publish lain (maker boleh)."
         )}

      {:error, :no_payslips} ->
        {:noreply, put_flash(socket, :error, "Belum ada slip. Generate dulu.")}

      {:error, :incomplete_payslips} ->
        {:noreply,
         put_flash(socket, :error, "Masih ada slip incomplete, belum bisa diterbitkan.")}

      {:error, :totals_changed} ->
        {:noreply,
         put_flash(socket, :error, "Total berubah dari snapshot persetujuan; ajukan ulang.")}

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
    {:noreply, socket |> assign(:selected_payslip_id, id) |> reload()}
  end

  def handle_event("correct", %{"correction" => attrs}, socket) do
    user = socket.assigns.current_scope.user
    {reason, attrs} = Map.pop(attrs, "reason")

    case Payroll.correct_payslip(socket.assigns.selected, attrs, user, reason) do
      {:ok, _payslip} ->
        {:noreply,
         socket |> put_flash(:info, "Koreksi tersimpan dan tercatat audit.") |> reload()}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Slip terbit tidak bisa dikoreksi.")}

      {:error, :locked} ->
        {:noreply, put_flash(socket, :error, "Run terkunci sesudah diajukan.")}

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

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "Alasan koreksi wajib diisi untuk semua komponen.")}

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
         |> reload()}

      {:error, :not_pegawai_tetap} ->
        {:noreply, put_flash(socket, :error, "Masa terakhir hanya untuk pegawai tetap (pajak).")}

      {:error, :december_final_period} ->
        {:noreply,
         put_flash(socket, :error, "Desember selalu masa pajak terakhir pegawai tetap.")}

      {:error, :published} ->
        {:noreply, put_flash(socket, :error, "Slip terbit tidak bisa diubah.")}

      {:error, :locked} ->
        {:noreply, put_flash(socket, :error, "Run terkunci sesudah diajukan.")}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}
    end
  end

  def handle_event("save_adjustment", %{"adjustment" => attrs}, socket) do
    user = socket.assigns.current_scope.user
    run = socket.assigns.run

    result =
      case socket.assigns.editing_adjustment_id do
        nil ->
          Payroll.create_adjustment(run, attrs, user)

        id ->
          adjustment = Enum.find(socket.assigns.active_adjustments, &(to_string(&1.id) == id))
          adjustment && Payroll.update_adjustment(adjustment, attrs, user)
      end

    case result do
      {:ok, _adjustment} ->
        {:noreply,
         socket
         |> assign(:editing_adjustment_id, nil)
         |> put_flash(:info, "Penyesuaian tersimpan, slip dihitung ulang, tercatat riwayat.")
         |> reload()}

      {:error, :locked} ->
        {:noreply, put_flash(socket, :error, "Run terkunci sesudah diajukan.")}

      {:error, :published} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Run terbit immutable. Buat penyesuaian koreksi periode lalu di run draf berikutnya."
         )}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Anda tidak memiliki izin mengelola payroll.")}

      {:error, _changeset} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Penyesuaian tidak valid: nama, kategori, jenis, nominal > 0, dan alasan wajib."
         )}

      _other ->
        {:noreply, put_flash(socket, :error, "Penyesuaian tidak ditemukan.")}
    end
  end

  def handle_event("edit_adjustment", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:editing_adjustment_id, id) |> reload()}
  end

  def handle_event("cancel_edit_adjustment", _params, socket) do
    {:noreply, socket |> assign(:editing_adjustment_id, nil) |> reload()}
  end

  def handle_event("delete_adjustment", %{"adjustment_id" => id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    adjustment = Enum.find(socket.assigns.active_adjustments, &(to_string(&1.id) == id))

    case adjustment && Payroll.delete_adjustment(adjustment, user, reason) do
      {:ok, _adjustment} ->
        {:noreply,
         socket
         |> put_flash(:info, "Penyesuaian ditarik (hapus lunak beralasan, jejak tetap terlihat).")
         |> reload()}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "Alasan menarik penyesuaian wajib diisi.")}

      {:error, _other} ->
        {:noreply, put_flash(socket, :error, "Menarik penyesuaian gagal.")}

      _other ->
        {:noreply, put_flash(socket, :error, "Penyesuaian tidak ditemukan.")}
    end
  end

  def handle_event("add_exclusion", %{"employee_id" => employee_id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    case Payroll.add_run_exclusion(socket.assigns.run, employee_id, reason, user) do
      {:ok, _exclusion} ->
        {:noreply,
         socket
         |> put_flash(:info, "Keputusan melewatkan karyawan tercatat beralasan.")
         |> reload()}

      {:error, _other} ->
        {:noreply,
         put_flash(socket, :error, "Keputusan tidak tersimpan: alasan wajib, satu per karyawan.")}
    end
  end

  def handle_event("remove_exclusion", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    exclusion = Enum.find(socket.assigns.exclusions, &(to_string(&1.id) == id))

    case exclusion && Payroll.remove_run_exclusion(exclusion, user) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Keputusan melewatkan dibatalkan.") |> reload()}

      _other ->
        {:noreply, put_flash(socket, :error, "Membatalkan keputusan gagal.")}
    end
  end

  defp blank_to_nil(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: String.trim(value)
  end

  defp blank_to_nil(_value), do: nil

  defp fmt_date(nil), do: "-"
  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp rp(amount), do: Payroll.format_rupiah(amount)

  defp total_rows(comparison) do
    [
      {"payslip_count", "Jumlah slip", :count},
      {"gross", "Total bruto", :money},
      {"bpjs_employee", "Total BPJS karyawan", :money},
      {"bpjs_employer", "Total BPJS perusahaan", :money},
      {"pph21", "Total PPh 21", :money},
      {"overtime", "Total lembur", :money},
      {"adjustment_add", "Penyesuaian penambah", :money},
      {"adjustment_deduct", "Penyesuaian pengurang", :money},
      {"net", "Total bersih", :money},
      {"incomplete_count", "Slip incomplete", :count}
    ]
    |> Enum.map(fn {key, label, kind} ->
      %{
        key: key,
        label: label,
        kind: kind,
        current: comparison.current[key],
        previous: comparison.previous && comparison.previous[key],
        diff: comparison.diffs[key]
      }
    end)
  end

  defp fmt_total(value, :count), do: to_string(value)
  defp fmt_total(value, :money), do: rp(value)

  defp snapshot_rate_label(nil), do: "belum dikonfigurasi"
  defp snapshot_rate_label(0), do: "Rp 0 (eksplisit)"
  defp snapshot_rate_label(value), do: rp(value)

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
            :if={@run.status == "draft" && @can_manage}
            id="generate-payslips"
            phx-click="generate"
            data-confirm={
              if @draft_corrections_count > 0 do
                "Generate ulang menghapus slip draf beserta #{@draft_corrections_count} koreksi komponen. Penyesuaian bernama tidak hilang. Lanjutkan?"
              end
            }
            class="btn btn-primary"
          >
            Generate Slip Draf
          </button>
          <button
            :if={@run.status == "draft" && @can_manage}
            id="submit-run"
            phx-click="submit_run"
            class="btn btn-secondary"
          >
            Ajukan Persetujuan
          </button>
          <button
            :if={@run.status == "draft" && @can_manage}
            id="delete-draft-run"
            phx-click="delete_draft_run"
            data-confirm="Hapus run draf ini? Slip draf dan penyesuaian di dalamnya hilang; klaim reimbursement kembali menunggu run berikutnya."
            class="btn btn-outline btn-error"
          >
            Hapus Run Draf
          </button>
          <button
            :if={@run.status == "menunggu_persetujuan" && @can_approve}
            id="approve-run"
            phx-click="approve_run"
            class="btn btn-primary"
          >
            Setujui
          </button>
          <button
            :if={@run.status == "disetujui" && @can_publish}
            id="publish-run"
            phx-click="publish"
            class="btn btn-secondary"
          >
            Terbitkan Slip
          </button>
        </:actions>
      </.header>

      <div
        :if={@run.status in ["menunggu_persetujuan", "disetujui"]}
        id="run-locked-note"
        class="alert alert-info mt-3"
      >
        <p>
          Run terkunci edit sesudah diajukan: generate, koreksi, dan penyesuaian
          ditolak sampai pemeriksa menolaknya kembali ke draf atau pengaju
          menariknya. Angka yang disetujui adalah angka yang diterbitkan.
          <span :if={@run.status == "menunggu_persetujuan" && @is_maker}>
            Anda maker run ini — persetujuan harus dari orang kedua
            (payroll.approve), termasuk bila Anda System Admin.
          </span>
        </p>
      </div>

      <div
        :if={@run.status == "menunggu_persetujuan" && @can_approve}
        id="reject-run-panel"
        class="card bg-base-200 mt-3 p-4"
      >
        <.form
          for={%{}}
          id="reject-run-form"
          phx-submit="reject_run"
          class="flex flex-wrap items-end gap-2"
        >
          <label class="form-control">
            <span class="label-text">Alasan penolakan (wajib, terkirim ke maker)</span>
            <input type="text" name="reason" class="input input-bordered min-h-11" />
          </label>
          <.button id="reject-run">Tolak, Kembalikan ke Draf</.button>
        </.form>
      </div>

      <div
        :if={@run.status == "menunggu_persetujuan" && @can_manage}
        id="withdraw-run-panel"
        class="card bg-base-200 mt-3 p-4"
      >
        <.form
          for={%{}}
          id="withdraw-run-form"
          phx-submit="withdraw_run"
          class="flex flex-wrap items-end gap-2"
        >
          <label class="form-control">
            <span class="label-text">Alasan penarikan (opsional)</span>
            <input type="text" name="reason" class="input input-bordered min-h-11" />
          </label>
          <.button id="withdraw-run">Tarik Pengajuan</.button>
        </.form>
      </div>

      <p :if={@run.status == "draft"} class="mt-3 text-sm opacity-70">
        Generate ulang menghapus slip draf beserta koreksinya
        ({@draft_corrections_count} koreksi saat ini); penyesuaian bernama
        tidak hilang. PPh 21 dihitung otomatis (TER/rekonsiliasi); koreksi
        komponen menghitung ulang pajaknya dan wajib alasan. Sesudah
        diajukan, run terkunci sampai pemeriksa memutuskan.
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

      <%!-- Snapshot total + perbandingan periode lalu (pemeriksa) --%>
      <section id="run-totals" class="card bg-base-200 mt-3 p-4">
        <p class="font-semibold">
          Snapshot total run ini
          <span :if={@comparison.previous_run} class="font-normal opacity-70">
            vs run terbit sebelumnya (gajian {fmt_date(@comparison.previous_run.payday_date)})
          </span>
        </p>
        <div class="overflow-x-auto">
          <table class="table table-sm" id="run-totals-table">
            <thead>
              <tr>
                <th>Total</th><th>Run ini</th>
                <th :if={@comparison.previous_run}>Periode lalu</th>
                <th :if={@comparison.previous_run}>Selisih</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- total_rows(@comparison)} id={"run-total-#{row.key}"}>
                <td>{row.label}</td>
                <td class="font-medium">{fmt_total(row.current, row.kind)}</td>
                <td :if={@comparison.previous_run}>{fmt_total(row.previous, row.kind)}</td>
                <td :if={@comparison.previous_run}>
                  {fmt_total(row.diff.diff, row.kind)}
                  <span :if={row.diff.percent} class="opacity-70">
                    ({row.diff.percent}%)
                  </span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div :if={@comparison.employee_changes != []} id="employee-net-changes" class="mt-2">
          <p class="text-sm font-medium">Perubahan bersih terbesar per karyawan:</p>
          <ul class="list-disc ps-5 text-sm">
            <li :for={change <- Enum.take(@comparison.employee_changes, 10)}>
              {change.employee.name}: {rp(change.old_net)} → {rp(change.new_net)} ({rp(change.diff)})
            </li>
          </ul>
        </div>
        <p :if={@run.overtime_rate_snapshot} id="run-rate-snapshot" class="mt-2 text-sm">
          Tarif lembur terpakai run ini (sumber {@run.overtime_rate_snapshot["source"]}<span :if={
            @run.overtime_rate_snapshot["effective_from"]
          }>, efektif {@run.overtime_rate_snapshot["effective_from"]}</span>):
          per jam {snapshot_rate_label(@run.overtime_rate_snapshot["rate_per_hour"])},
          flat {snapshot_rate_label(@run.overtime_rate_snapshot["flat_rate"])},
          flat Harian {snapshot_rate_label(@run.overtime_rate_snapshot["daily_flat_per_hour"])},
          kelipatan libur {if @run.overtime_rate_snapshot["holiday_multiplier_bp"],
            do: "#{Float.round(@run.overtime_rate_snapshot["holiday_multiplier_bp"] / 10_000, 2)}x",
            else: "belum dikonfigurasi"}.
        </p>
        <p
          :if={@rates_changed}
          id="rates-changed-warning"
          class="mt-1 text-sm font-medium text-warning"
        >
          Tarif berubah sejak generate — generate ulang untuk memakai yang baru
          (slip draf tidak berubah diam-diam).
        </p>
        <p :if={@tax_completeness} id="run-tax-completeness" class="mt-1 text-sm">
          Kelengkapan pajak {@tax_completeness.tax_year}: {length(@tax_completeness.missing_profile)} belum ada profil, {length(
            @tax_completeness.opening_unconfirmed
          )} saldo awal belum dikonfirmasi, {length(@tax_completeness.npwp_unchecked)} NPWP/NIK belum dicek.
        </p>
      </section>

      <%!-- Pratinjau dampak tarif periode run --%>
      <section id="overtime-impact" class="card bg-base-200 mt-3 p-4">
        <p class="font-semibold">Pratinjau dampak tarif lembur periode ini</p>
        <p class="text-sm">
          {@impact.total_requests} pengajuan lembur disetujui, {@impact.total_employees} karyawan.
          <span :if={@impact.any_missing?} class="font-medium text-error">
            {@impact.missing_requests} pengajuan ({@impact.missing_employees} karyawan)
            tarifnya kosong — slip incomplete, run tidak bisa diajukan.
            <.link navigate={~p"/hr/penggajian/tarif-lembur"} class="link">
              Isi tarif lembur
            </.link>
          </span>
          <span :if={not @impact.any_missing?}>
            Tidak ada kebutuhan tarif yang kosong
            (tarif kosong tanpa lembur disetujui tidak memblokir).
          </span>
        </p>
        <ul class="mt-1 list-disc ps-5 text-sm">
          <li :for={group <- @impact.groups} :if={group.requests > 0}>
            {group.label}: {group.requests} pengajuan, {group.employees} karyawan
            <span :if={group.missing?} class="font-medium text-error">
              — tarif belum dikonfigurasi
            </span>
          </li>
        </ul>
      </section>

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
        <.report_export_button
          id="unduh-laporan-bpjs"
          report="bpjs"
          params={%{"run_id" => @run.id}}
          datasets={[{"ringkasan", "Ringkasan Lembaga"}, {"karyawan", "Per Karyawan"}]}
          pdf_note="PDF ringkasan per lembaga saja; rincian per karyawan hanya CSV/XLSX. Tanpa nomor kepesertaan."
        />
      </div>

      <p
        :if={
          Hris.Authorization.can?(@current_scope.user, "payroll.view") ||
            Hris.Authorization.can?(@current_scope.user, "payroll.manage")
        }
        class="mt-3 text-sm"
      >
        Rekap iuran BPJS periode ini (Kesehatan vs Ketenagakerjaan, status terbayar):
        <.link
          navigate={~p"/hr/penggajian/rekap-bpjs?run_id=#{@run.id}"}
          id="run-bpjs-recap-link"
          class="link"
        >
          Buka Rekap BPJS
        </.link>
        <span :if={@run.status != "published"} class="opacity-70">
          (pratinjau belum terbit, belum bisa ditandai terbayar)
        </span>
      </p>

      <div :if={@missing != []} id="missing-config-list" class="alert alert-warning mt-3">
        <div>
          <p class="font-semibold">
            Konfigurasi gaji belum lengkap (tidak dibuatkan slip, memblokir pengajuan
            kecuali keputusan beralasan):
          </p>
          <ul class="list-disc ps-5">
            <li :for={entry <- @missing} id={"missing-#{entry.employee.id}"}>
              {entry.employee.name} — {Enum.join(entry.reasons, "; ")}
              <span
                :if={exclusion = Enum.find(@exclusions, &(&1.employee_id == entry.employee.id))}
                class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Dilewatkan: {exclusion.reason}
              </span>
              <.form
                :if={
                  @run.status == "draft" && @can_manage &&
                    not Enum.any?(@exclusions, &(&1.employee_id == entry.employee.id))
                }
                for={%{}}
                id={"exclusion-form-#{entry.employee.id}"}
                phx-submit="add_exclusion"
                class="mt-1 flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="employee_id" value={entry.employee.id} />
                <label class="form-control">
                  <span class="label-text">Alasan melewatkan periode ini</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" />
                </label>
                <.button id={"add-exclusion-#{entry.employee.id}"}>
                  Catat Keputusan Melewatkan
                </.button>
              </.form>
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

      <div :if={@exclusions != []} id="run-exclusions" class="card bg-base-200 mt-3 p-4">
        <p class="font-semibold">Keputusan melewatkan karyawan tanpa slip</p>
        <ul class="list-disc ps-5 text-sm">
          <li :for={exclusion <- @exclusions} id={"exclusion-#{exclusion.id}"}>
            {exclusion.employee.name} — {exclusion.reason} (oleh {(exclusion.created_by &&
                                                                     exclusion.created_by.email) ||
              "—"})
            <button
              :if={@run.status == "draft" && @can_manage}
              id={"remove-exclusion-#{exclusion.id}"}
              phx-click="remove_exclusion"
              phx-value-id={exclusion.id}
              class="btn btn-ghost btn-sm min-h-11"
            >
              Batalkan
            </button>
          </li>
        </ul>
      </div>

      <section id="pasal63-panel" class="card bg-base-200 mt-3 p-4 space-y-2">
        <p class="font-semibold">Batas 50% PP 36/2021 Pasal 65</p>
        <p class="text-sm opacity-70">
          Jumlah potongan Pasal 63 (cicilan kasbon selalu; potongan lain
          bawaan Pasal 63 sampai ditandai lain; BPJS/PPh 21 tidak dihitung)
          maks 50% bruto komponen upah di luar reimbursement/THR
          [konfirmasi HR/ahli]. Cicilan kasbon menyusut sampai batas,
          selisih bergeser periode berikutnya.
        </p>
        <p
          :if={Enum.all?(@pasal63_report, &(not &1.capped? and not &1.over?))}
          id="pasal63-ok"
          class="text-sm"
        >
          Tidak ada slip yang melewati batas 50% atau cicilannya dikurangi.
        </p>
        <ul class="space-y-1 text-sm">
          <li
            :for={entry <- Enum.filter(@pasal63_report, &(&1.capped? or &1.over?))}
            id={"pasal63-#{entry.employee.id}"}
            class="tabular-nums"
          >
            <span class="font-semibold">{entry.employee.name}</span>
            · bruto upah {rp(entry.base)} ·
            batas 50% {rp(entry.limit)} · potongan Pasal 63 non-kasbon {rp(entry.non_loan_total)} ·
            cicilan kasbon {rp(entry.loan_total)}
            <span :if={entry.capped?} class="badge badge-warning whitespace-nowrap">
              Cicilan dikurangi batas 50%
            </span>
            <span :if={entry.non_loan_over?} class="badge badge-error whitespace-nowrap">
              Non-kasbon saja &gt;50% — run tidak bisa diajukan
            </span>
          </li>
        </ul>
      </section>

      <%!-- Penyesuaian bernama --%>
      <section id="adjustments" class="card bg-base-200 mt-3 p-4 space-y-3">
        <p class="font-semibold">Penyesuaian manual bernama</p>
        <p
          :if={@adjustments_without_slip != []}
          id="adjustments-without-slip"
          class="text-sm font-medium text-error"
        >
          {length(@adjustments_without_slip)} penyesuaian tanpa slip — memblokir
          pengajuan sampai slipnya ada atau penyesuaiannya ditarik.
        </p>
        <p :if={@adjustments == []} id="adjustments-empty" class="text-sm">
          Belum ada penyesuaian. Rapel/bonus/potongan/koreksi periode lalu
          dibuat di sini sebagai baris bernama beralasan, bukan lewat database.
        </p>
        <div class="space-y-2">
          <article
            :for={adjustment <- @adjustments}
            id={"adjustment-#{adjustment.id}"}
            class="rounded-box p-3 ring-1 ring-base-300"
          >
            <p class="flex flex-wrap items-center gap-2">
              <span class="font-semibold">{adjustment.employee.name}</span>
              <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                {Adjustment.kind_label(adjustment.kind)}
              </span>
              <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                {Adjustment.category_label(adjustment.category)}
              </span>
              <span
                :if={adjustment.deleted_at}
                class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Ditarik
              </span>
              <span
                :if={adjustment.loan_repayment_id}
                class="badge badge-info h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Cicilan kasbon sistem
              </span>
              <span
                :if={Adjustment.pasal63?(adjustment)}
                class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Potongan Pasal 63
              </span>
              <span
                :if={adjustment.thr_tax_correction}
                class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Koreksi masa pajak THR
              </span>
            </p>
            <p class="mt-1 text-sm">
              {adjustment.label}: {rp(adjustment.amount)} ({if adjustment.taxable,
                do: "kena pajak",
                else: "tidak kena pajak"})
              <span :if={adjustment.source_payday_date}>
                · periode asal gajian {fmt_date(adjustment.source_payday_date)}
              </span>
            </p>
            <p class="text-sm opacity-70">Alasan: {adjustment.reason}</p>
            <p :if={adjustment.deleted_at} class="text-sm opacity-70">
              Ditarik: {adjustment.delete_reason}
            </p>
            <div
              :if={
                is_nil(adjustment.deleted_at) && is_nil(adjustment.thr_payslip_id) &&
                  is_nil(adjustment.reimbursement_claim_id) &&
                  is_nil(adjustment.loan_repayment_id) &&
                  @run.status == "draft" && @can_manage
              }
              class="mt-2 flex flex-wrap items-end gap-2"
            >
              <button
                id={"edit-adjustment-#{adjustment.id}"}
                phx-click="edit_adjustment"
                phx-value-id={adjustment.id}
                class="btn btn-outline btn-sm min-h-11"
              >
                Ubah
              </button>
              <.form
                for={%{}}
                id={"delete-adjustment-form-#{adjustment.id}"}
                phx-submit="delete_adjustment"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="adjustment_id" value={adjustment.id} />
                <label class="form-control">
                  <span class="label-text">Alasan menarik</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" />
                </label>
                <.button id={"delete-adjustment-#{adjustment.id}"}>Tarik</.button>
              </.form>
            </div>
          </article>
        </div>

        <.form
          :if={@run.status == "draft" && @can_manage}
          for={@adjustment_form}
          id="adjustment-form"
          phx-submit="save_adjustment"
          class="grid gap-2 border-t border-base-300 pt-3 sm:grid-cols-2"
        >
          <p class="font-semibold sm:col-span-2">
            {if @editing_adjustment_id, do: "Ubah penyesuaian", else: "Penyesuaian baru"}
          </p>
          <label class="form-control">
            <span class="label-text">Karyawan</span>
            <select name="adjustment[employee_id]" class="select select-bordered min-h-11" required>
              <option value="">Pilih karyawan</option>
              <option
                :for={employee <- @employees}
                value={employee.id}
                selected={to_string(employee.id) == to_string(@adjustment_form[:employee_id].value)}
              >
                {employee.name} ({employee.employee_code})
              </option>
            </select>
          </label>
          <.input field={@adjustment_form[:label]} type="text" label="Nama tampil di slip" required />
          <label class="form-control">
            <span class="label-text">Kategori</span>
            <select name="adjustment[category]" class="select select-bordered min-h-11">
              <option
                :for={
                  category <- Adjustment.categories() -- ["thr", "reimbursement", "cicilan_kasbon"]
                }
                value={category}
                selected={category == @adjustment_form[:category].value}
              >
                {Adjustment.category_label(category)}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Jenis</span>
            <select name="adjustment[kind]" class="select select-bordered min-h-11">
              <option value="penambah" selected={@adjustment_form[:kind].value == "penambah"}>
                Penambah
              </option>
              <option value="pengurang" selected={@adjustment_form[:kind].value == "pengurang"}>
                Pengurang
              </option>
            </select>
          </label>
          <.input
            field={@adjustment_form[:amount]}
            type="number"
            label="Nominal (Rp)"
            min="1"
            required
          />
          <label class="form-control">
            <span class="label-text">Kena pajak</span>
            <select name="adjustment[taxable]" class="select select-bordered min-h-11">
              <option value="" selected={@adjustment_form[:taxable].value in [nil, ""]}>
                Bawaan (penambah ya, pengurang tidak)
              </option>
              <option value="true" selected={@adjustment_form[:taxable].value == "true"}>
                Kena pajak
              </option>
              <option value="false" selected={@adjustment_form[:taxable].value == "false"}>
                Tidak kena pajak
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Potongan Pasal 63 (batas 50% Pasal 65)</span>
            <select name="adjustment[pasal63]" class="select select-bordered min-h-11">
              <option value="" selected={@adjustment_form[:pasal63].value in [nil, ""]}>
                Bawaan kategori (potongan lain = Pasal 63)
              </option>
              <option value="true" selected={@adjustment_form[:pasal63].value == "true"}>
                Pasal 63 (hitung batas 50%)
              </option>
              <option value="false" selected={@adjustment_form[:pasal63].value == "false"}>
                Bukan Pasal 63 (tandai lain)
              </option>
            </select>
          </label>
          <.input
            field={@adjustment_form[:source_payday_date]}
            type="date"
            label="Periode asal (gajian, untuk koreksi periode lalu)"
          />
          <.input field={@adjustment_form[:reason]} type="text" label="Alasan (wajib)" required />
          <div class="flex gap-2 sm:col-span-2">
            <.button id="save-adjustment">Simpan Penyesuaian</.button>
            <button
              :if={@editing_adjustment_id}
              type="button"
              id="cancel-edit-adjustment"
              phx-click="cancel_edit_adjustment"
              class="btn btn-ghost min-h-11"
            >
              Batal ubah
            </button>
          </div>
        </.form>
        <p :if={@run.status == "published"} class="text-sm opacity-70">
          Run terbit immutable. Koreksi sesudah terbit dibuat sebagai
          penyesuaian kategori koreksi periode lalu/rapel di run draf
          berikutnya dengan periode asal menunjuk run ini.
        </p>
      </section>

      <div :if={@later_adjustments != []} id="later-adjustments" class="card bg-base-200 mt-3 p-4">
        <p class="font-semibold">Koreksi di periode berikutnya untuk run ini</p>
        <ul class="list-disc ps-5 text-sm">
          <li :for={adjustment <- @later_adjustments}>
            {adjustment.employee.name} — {adjustment.label} {rp(adjustment.amount)} di run gajian {fmt_date(
              adjustment.payroll_run.payday_date
            )}
            <.link navigate={~p"/hr/penggajian/#{adjustment.payroll_run_id}"} class="link">
              Buka run
            </.link>
          </li>
        </ul>
      </div>

      <%!-- Rincian slip: hanya payroll.view --%>
      <p :if={not @can_view_slips} id="slips-hidden-approve-only" class="mt-3 text-sm opacity-70">
        Rincian slip hanya untuk pemegang payroll.view. Sebagai pemeriksa
        (payroll.approve) Anda melihat snapshot total, perbandingan, dan
        penanda di atas; pasangkan payroll.view di Setting bila perlu rincian.
      </p>

      <div :if={@can_view_slips} class="mt-3 space-y-3 md:hidden">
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
            <div :if={payslip.adjustment_add_total > 0} class="flex gap-2">
              <dt class="text-base-content/60">Penyesuaian penambah</dt>
              <dd>{rp(payslip.adjustment_add_total)}</dd>
            </div>
            <div :if={payslip.adjustment_deduct_total > 0} class="flex gap-2">
              <dt class="text-base-content/60">Penyesuaian pengurang</dt>
              <dd>{rp(payslip.adjustment_deduct_total)}</dd>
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

      <div :if={@can_view_slips} class="hidden overflow-x-auto md:block">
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
                  class="btn btn-sm min-h-11"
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

      <div
        :if={@selected && @can_view_slips}
        id="selected-payslip-tax"
        class="card bg-base-200 p-4 mt-3 space-y-2"
      >
        <p class="font-semibold">Slip {@selected.employee.name}</p>
        <div
          :if={
            Enum.any?(
              @active_adjustments,
              &(&1.employee_id == @selected.employee_id)
            )
          }
          id="selected-adjustments"
          class="text-sm"
        >
          <p class="font-medium">Baris penyesuaian:</p>
          <ul class="list-disc ps-5">
            <li
              :for={adjustment <- @active_adjustments}
              :if={adjustment.employee_id == @selected.employee_id}
            >
              {adjustment.label} ({Adjustment.kind_label(adjustment.kind)}): {rp(adjustment.amount)}
            </li>
          </ul>
        </div>
        <.payslip_tax_detail slip={@selected} id="hr-pph21-detail" />
        <div
          :if={
            @run.status == "draft" && @can_manage &&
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
        :if={@selected && @run.status == "draft" && @can_manage && @can_view_slips}
        id="correction-panel"
        class="card bg-base-200 p-4 space-y-3 mt-3"
      >
        <p class="font-semibold">Koreksi slip {@selected.employee.name}</p>
        <p class="text-sm opacity-70">
          BPJS porsi perusahaan {rp(@selected.bpjs_employer_total)} tidak
          mengurangi gaji bersih. Koreksi komponen upah tidak menghitung
          ulang BPJS — koreksi potongan BPJS karyawan secara eksplisit
          bila perlu — tetapi menghitung ulang PPh 21 mesin (override
          dipertahankan + peringatan). Mengubah PPh 21 = override.
          Alasan wajib untuk semua koreksi.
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
            label="Alasan koreksi (wajib)"
            required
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

      <section :if={@approvals != []} id="approval-history" class="card bg-base-200 mt-3 p-4">
        <p class="font-semibold">Riwayat persetujuan</p>
        <ul class="list-disc ps-5 text-sm">
          <li :for={approval <- @approvals} id={"approval-#{approval.id}"}>
            {RunApproval.event_label(approval.event)} oleh {(approval.actor &&
                                                               approval.actor.email) || "—"}
            <span :if={approval.reason}>— {approval.reason}</span>
            <span :if={approval.totals} class="opacity-70">
              (total bersih {rp(approval.totals["net"] || 0)}, {approval.totals["payslip_count"]} slip)
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
