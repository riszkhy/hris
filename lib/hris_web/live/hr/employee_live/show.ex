defmodule HrisWeb.Hr.EmployeeLive.Show do
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents, only: [offboarding_status_badge: 1]
  import HrisWeb.OnboardingComponents

  alias Hris.Employees
  alias Hris.Employees.Employee
  alias Hris.Offboarding
  alias Hris.Onboarding
  alias Hris.Payroll
  alias Hris.Payroll.Tax

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    employee = Employees.get_employee!(id)
    user = socket.assigns.current_scope.user

    # Tautan + badge dokumen hanya pemegang izin dokumen (Sprint 13).
    can_documents =
      Hris.Authorization.can?(user, "documents.view") or
        Hris.Authorization.can?(user, "documents.manage")

    # Riwayat appraisal (Sprint 15) hanya pemegang appraisal.view/
    # manage; nilai tidak tampil ke pemegang employees.view saja.
    can_appraisal = Hris.Appraisal.can_view?(user)

    # Panel onboarding (Sprint 17) gate onboarding.view/manage.
    can_onboarding = Onboarding.can_view?(user)
    onboarding = if can_onboarding, do: Onboarding.latest_for_employee(employee.id)

    # Panel offboarding (Sprint 18) gate offboarding.view/manage;
    # jenis keluar tampil di panel HR ini, rincian alasan tidak.
    can_offboarding = Offboarding.can_view?(user)
    offboarding = if can_offboarding, do: Offboarding.latest_for_employee(employee.id)

    # Data pajak (Sprint 19 FR-17) hanya pemegang payroll.tax;
    # atasan/employees.view saja tidak melihatnya.
    can_tax = Payroll.can_tax?(user)
    tax_year = Hris.Attendance.jakarta_today().year

    {:ok,
     socket
     |> assign(:page_title, employee.name)
     |> assign(:can_tax, can_tax)
     |> assign(:tax_year, tax_year)
     |> assign(:tax_profiles, if(can_tax, do: Payroll.list_tax_profiles(employee.id), else: []))
     |> assign(:tax_form, tax_form(employee, tax_year))
     |> assign(:employee, employee)
     |> assign(:can_documents, can_documents)
     |> assign(:can_appraisal, can_appraisal)
     |> assign(
       :appraisal_history,
       if(can_appraisal, do: Hris.Appraisal.history_for_employee(user, employee.id), else: [])
     )
     |> assign(
       :document_completeness,
       if(can_documents, do: Hris.Documents.completeness(employee))
     )
     |> assign(:can_onboarding, can_onboarding)
     |> assign(:can_onboarding_manage, Onboarding.can_manage?(user))
     |> assign(:onboarding, onboarding)
     |> assign(
       :onboarding_entry,
       onboarding && Onboarding.decorate(onboarding, Hris.Attendance.jakarta_today(), user)
     )
     |> assign(:onboarding_start_form, to_form(%{"start_on" => ""}, as: :onboarding_start))
     |> assign(:can_offboarding, can_offboarding)
     |> assign(:can_offboarding_manage, Offboarding.can_manage?(user))
     |> assign(:offboarding, offboarding)
     |> assign(
       :offboarding_entry,
       offboarding && Offboarding.decorate(offboarding, Hris.Attendance.jakarta_today(), user)
     )}
  end

  @impl true
  def handle_event("start_onboarding", %{"onboarding_start" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Onboarding.start_onboarding(user, socket.assigns.employee.id, params) do
      {:ok, onboarding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Onboarding #{onboarding.snapshot_name} dimulai.")
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, {:already_running, onboarding}} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message({:already_running, onboarding}))
         |> push_navigate(to: ~p"/hr/onboarding/#{onboarding.id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("tax_year_change", %{"tax_year" => year}, socket) do
    case Integer.parse(to_string(year)) do
      {tax_year, ""} ->
        {:noreply,
         socket
         |> assign(:tax_year, tax_year)
         |> assign(:tax_form, tax_form(socket.assigns.employee, tax_year))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("save_tax_profile", %{"tax_profile" => params}, socket) do
    user = socket.assigns.current_scope.user
    {reason, attrs} = Map.pop(params, "reason")
    {confirm_opening, attrs} = Map.pop(attrs, "confirm_opening")

    case Payroll.upsert_tax_profile(socket.assigns.employee, attrs, user, reason,
           confirm_opening: confirm_opening in ["true", "1", true]
         ) do
      {:ok, profile} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Data pajak #{profile.tax_year} tersimpan (PTKP #{Tax.ptkp_label(profile.ptkp_status)}, kategori TER #{Tax.category(profile.ptkp_status)})."
         )
         |> assign(:tax_profiles, Payroll.list_tax_profiles(socket.assigns.employee.id))
         |> assign(:tax_year, profile.tax_year)
         |> assign(:tax_form, tax_form(socket.assigns.employee, profile.tax_year))}

      {:error, :unauthorized} ->
        {:noreply,
         put_flash(socket, :error, "Anda tidak memiliki izin data pajak (payroll.tax).")}

      {:error, :opening_reason_required} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Saldo awal wajib alasan + sumber. Isi alasan lalu simpan lagi."
         )}

      {:error, :correction_reason_required} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Profil tahun ini sudah dipakai slip terbit: perubahan wajib alasan koreksi."
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Data pajak tidak valid: #{changeset_errors(changeset)}")
         |> assign(:tax_form, to_form(params, as: :tax_profile))}
    end
  end

  defp tax_form(employee, tax_year) do
    profile = Payroll.get_tax_profile(employee.id, tax_year)

    to_form(
      %{
        "tax_year" => tax_year,
        "ptkp_status" => (profile && profile.ptkp_status) || "",
        "tax_class" => (profile && profile.tax_class) || Tax.suggested_tax_class(employee.status),
        "npwp_status" => (profile && profile.npwp_status) || "belum_dicek",
        "npwp_checked_on" => profile && profile.npwp_checked_on,
        "opening_gross" => (profile && profile.opening_gross) || 0,
        "opening_pph21" => (profile && profile.opening_pph21) || 0,
        "opening_employee_contributions" =>
          (profile && profile.opening_employee_contributions) || 0,
        "opening_months" => (profile && profile.opening_months) || 0,
        "opening_zakat" => (profile && profile.opening_zakat) || 0,
        "annual_zakat" => (profile && profile.annual_zakat) || 0,
        "opening_source" => (profile && profile.opening_source) || "",
        "confirm_opening" =>
          if(profile && Hris.Payroll.TaxProfile.opening_confirmed?(profile),
            do: "true",
            else: "false"
          ),
        "reason" => ""
      },
      as: :tax_profile
    )
  end

  defp changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp fmt_date(nil), do: "—"
  defp fmt_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/karyawan">
      <.header>
        {@employee.name}
        <:subtitle>
          {Employee.status_label(@employee.status)}
          <span :if={Employee.in_probation?(@employee)} class="badge badge-warning">
            Dalam probation
          </span>
        </:subtitle>
        <:actions>
          <.link
            :if={@can_documents}
            navigate={~p"/hr/karyawan/#{@employee.id}/dokumen"}
            id="employee-documents-link"
            class="btn btn-primary btn-soft min-h-11"
          >
            Dokumen
          </.link>
          <.link navigate={~p"/hr/karyawan/#{@employee}/edit"} class="btn btn-primary">
            Edit
          </.link>
          <.link navigate={~p"/hr/karyawan"} class="btn btn-ghost">Kembali</.link>
        </:actions>
      </.header>

      <.list>
        <:item title="Kode / NIK">{@employee.employee_code}</:item>
        <:item title="Status">{Employee.status_label(@employee.status)}</:item>
        <:item title="Departemen">{(@employee.department && @employee.department.name) || "—"}</:item>
        <:item title="Jabatan">{(@employee.position && @employee.position.name) || "—"}</:item>
        <:item title="Atasan langsung">
          {(@employee.supervisor && @employee.supervisor.name) || "—"}
        </:item>
        <:item title="Tanggal masuk">{fmt_date(@employee.hire_date)}</:item>
        <:item :if={@employee.status == "tetap"} title="Probation sampai">
          {fmt_date(@employee.probation_until)}
        </:item>
        <:item :if={@employee.status == "kontrak"} title="Kontrak sampai">
          {fmt_date(@employee.contract_until)}
        </:item>
        <:item title="Akun login">{(@employee.user && @employee.user.email) || "—"}</:item>
        <:item title="Aktif">{if @employee.active, do: "Ya", else: "Tidak"}</:item>
        <:item :if={@can_documents} title="Dokumen wajib">
          <span id="employee-documents-completeness">
            {length(@document_completeness.fulfilled)}/{length(@document_completeness.required)} terpenuhi
            <span :if={@document_completeness.missing != []}>
              , kurang {Enum.map_join(
                @document_completeness.missing,
                ", ",
                &Hris.Documents.kind_label/1
              )}
            </span>
          </span>
        </:item>
      </.list>

      <section :if={@can_tax} id="employee-tax" class="mt-6 space-y-3">
        <h2 class="text-lg font-semibold">Data Pajak (PPh 21)</h2>
        <p class="text-sm text-base-content/70">
          Status PTKP awal tahun menentukan kategori TER + nilai PTKP.
          Nomor NPWP/NIK penuh tidak disimpan di HRIS — hanya statusnya.
          Profil kosong membuat slip incomplete dan run tidak bisa
          diterbitkan. Klasifikasi usulan dari status karyawan wajib
          dikonfirmasi HR per karyawan.
        </p>

        <div :if={@tax_profiles != []} id="tax-profile-list" class="space-y-2">
          <div
            :for={profile <- @tax_profiles}
            id={"tax-profile-#{profile.tax_year}"}
            class="rounded-box bg-base-200/60 p-4 text-sm space-y-1"
          >
            <p class="font-medium">
              {profile.tax_year} · PTKP {Tax.ptkp_label(profile.ptkp_status)} ·
              kategori TER {Tax.category(profile.ptkp_status)} · {Tax.tax_class_label(
                profile.tax_class
              )}
            </p>
            <p>
              NPWP/NIK: {Tax.npwp_status_label(profile.npwp_status)}
              <span :if={profile.npwp_checked_on}>
                (dicek {fmt_date(profile.npwp_checked_on)})
              </span>
            </p>
            <p
              :if={not Hris.Payroll.TaxProfile.opening_confirmed?(profile)}
              class="font-medium text-warning"
            >
              Saldo awal belum dikonfirmasi (angka 0 belum berarti mulai dari nol).
            </p>
            <p :if={Hris.Payroll.TaxProfile.opening_confirmed?(profile)}>
              Saldo awal terkonfirmasi
              <span :if={profile.opening_confirmed_at}>
                pada {Calendar.strftime(profile.opening_confirmed_at, "%d/%m/%Y")}
              </span>
              <span :if={profile.opening_confirmed_by}>
                oleh {profile.opening_confirmed_by.email}
              </span>.
            </p>
            <p :if={Hris.Payroll.TaxProfile.opening_recorded?(profile)}>
              Saldo awal: bruto {Payroll.format_rupiah(profile.opening_gross)},
              sudah dipotong {Payroll.format_rupiah(profile.opening_pph21)},
              iuran {Payroll.format_rupiah(profile.opening_employee_contributions)}, {profile.opening_months} bulan
              <span :if={profile.opening_source}>({profile.opening_source})</span>
            </p>
            <ul :if={profile.history != []} class="list-disc ps-5 text-base-content/70">
              <li :for={entry <- profile.history}>
                {entry.action}: {entry.detail}
                <span :if={entry.reason}>— alasan: {entry.reason}</span>
                <span :if={entry.actor}>oleh {entry.actor.email}</span>
              </li>
            </ul>
          </div>
        </div>
        <p :if={@tax_profiles == []} id="tax-profile-empty" class="text-sm text-error">
          Belum ada profil pajak. Isi formulir di bawah sebelum generate payroll.
        </p>

        <.form for={%{}} id="tax-year-form" phx-change="tax_year_change" class="flex gap-2">
          <label class="form-control">
            <span class="label-text">Tahun pajak yang disunting</span>
            <select name="tax_year" id="tax-year-select" class="select select-bordered min-h-11">
              <option
                :for={year <- [@tax_year - 1, @tax_year, @tax_year + 1]}
                value={year}
                selected={year == @tax_year}
              >
                {year}
              </option>
            </select>
          </label>
        </.form>

        <.form
          for={@tax_form}
          id="tax-profile-form"
          phx-submit="save_tax_profile"
          class="grid gap-2 sm:grid-cols-2"
        >
          <.input field={@tax_form[:tax_year]} type="number" label="Tahun pajak" />
          <.input
            field={@tax_form[:ptkp_status]}
            type="select"
            label="Status PTKP awal tahun"
            prompt="Pilih status PTKP"
            options={
              for status <- Tax.ptkp_statuses() do
                {"#{Tax.ptkp_label(status)} (TER #{Tax.category(status)})", status}
              end
            }
          />
          <.input
            field={@tax_form[:tax_class]}
            type="select"
            label="Klasifikasi pajak (konfirmasi HR)"
            options={for class <- Tax.tax_classes(), do: {Tax.tax_class_label(class), class}}
          />
          <.input
            field={@tax_form[:npwp_status]}
            type="select"
            label="Status NPWP/NIK (tanpa nomor)"
            options={for status <- Tax.npwp_statuses(), do: {Tax.npwp_status_label(status), status}}
          />
          <.input field={@tax_form[:npwp_checked_on]} type="date" label="Tanggal dicek" />
          <.input
            field={@tax_form[:opening_gross]}
            type="number"
            label="Saldo awal: bruto kumulatif (Rp)"
            min="0"
          />
          <.input
            field={@tax_form[:opening_pph21]}
            type="number"
            label="Saldo awal: PPh 21 sudah dipotong (Rp)"
            min="0"
          />
          <.input
            field={@tax_form[:opening_employee_contributions]}
            type="number"
            label="Saldo awal: iuran JHT/JP karyawan (Rp)"
            min="0"
          />
          <.input
            field={@tax_form[:opening_months]}
            type="number"
            label="Saldo awal: bulan bekerja sebelum sistem"
            min="0"
            max="12"
          />
          <.input
            field={@tax_form[:opening_zakat]}
            type="number"
            label="Saldo awal: zakat via pemberi kerja (Rp)"
            min="0"
          />
          <.input
            field={@tax_form[:annual_zakat]}
            type="number"
            label="Zakat tahunan via perusahaan (Rp)"
            min="0"
          />
          <.input
            field={@tax_form[:opening_source]}
            type="text"
            label="Sumber saldo awal (bukti potong/catatan perusahaan)"
          />
          <.input
            field={@tax_form[:reason]}
            type="text"
            label="Alasan (wajib untuk saldo awal / koreksi sesudah slip terbit)"
          />
          <.input
            field={@tax_form[:confirm_opening]}
            type="checkbox"
            label="Saldo awal di atas sudah dikonfirmasi (termasuk bila nol = memang mulai dari nol)"
          />
          <.button>Simpan Data Pajak</.button>
        </.form>
      </section>

      <section :if={@can_onboarding} id="employee-onboarding" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Onboarding</h2>
        <div :if={@onboarding_entry} class="space-y-2 rounded-box bg-base-200/60 p-4">
          <div class="flex flex-wrap items-center gap-2">
            <.onboarding_status_badge status={@onboarding.status} />
            <span class="text-sm">
              mulai kerja {Onboarding.format_date(@onboarding.start_on)} · {Hris.Onboarding.EmployeeOnboarding.source_label(
                @onboarding.source
              )}
            </span>
            <.link
              navigate={~p"/hr/onboarding/#{@onboarding.id}"}
              id="employee-onboarding-link"
              class="btn btn-primary btn-soft btn-sm min-h-11"
            >
              Lihat checklist
            </.link>
          </div>
          <.progress_bar entry={@onboarding_entry} />
        </div>
        <div :if={is_nil(@onboarding_entry)} class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm">Karyawan ini belum pernah onboarding.</p>
          <.form
            :if={@can_onboarding_manage}
            for={@onboarding_start_form}
            id="employee-onboarding-start-form"
            phx-submit="start_onboarding"
            class="mt-3 flex flex-wrap items-end gap-2"
          >
            <.input
              field={@onboarding_start_form[:start_on]}
              type="date"
              label="Tanggal mulai kerja (kosong = tanggal masuk)"
            />
            <button type="submit" class="btn btn-primary min-h-11">Mulai Onboarding</button>
          </.form>
        </div>
        <.form
          :if={@onboarding_entry && @onboarding.status != "berjalan" && @can_onboarding_manage}
          for={@onboarding_start_form}
          id="employee-onboarding-restart-form"
          phx-submit="start_onboarding"
          class="flex flex-wrap items-end gap-2"
        >
          <.input
            field={@onboarding_start_form[:start_on]}
            type="date"
            label="Mulai onboarding lagi (transfer/kembali bekerja)"
          />
          <button type="submit" class="btn btn-outline min-h-11">Mulai Lagi</button>
        </.form>
      </section>

      <section :if={@can_offboarding} id="employee-offboarding" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Offboarding</h2>
        <div :if={@offboarding_entry} class="space-y-2 rounded-box bg-base-200/60 p-4">
          <div class="flex flex-wrap items-center gap-2">
            <.offboarding_status_badge status={@offboarding.status} />
            <span class="text-sm break-words">
              {Hris.Offboarding.EmployeeOffboarding.exit_type_label(@offboarding.exit_type)} · hari terakhir {Offboarding.format_date(
                @offboarding.effective_on
              )}
            </span>
            <.link
              navigate={~p"/hr/offboarding/#{@offboarding.id}"}
              id="employee-offboarding-link"
              class="btn btn-primary btn-soft btn-sm min-h-11"
            >
              Lihat checklist
            </.link>
          </div>
          <HrisWeb.OffboardingComponents.progress_bar entry={@offboarding_entry} />
        </div>
        <div :if={is_nil(@offboarding_entry)} class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm">Karyawan ini belum pernah offboarding.</p>
          <.link
            :if={@can_offboarding_manage}
            navigate={~p"/hr/offboarding?employee_id=#{@employee.id}"}
            id="employee-offboarding-start-link"
            class="btn btn-primary mt-3 min-h-11"
          >
            Mulai Offboarding
          </.link>
        </div>
        <.link
          :if={@offboarding_entry && @offboarding.status != "berjalan" && @can_offboarding_manage}
          navigate={~p"/hr/offboarding?employee_id=#{@employee.id}"}
          id="employee-offboarding-restart-link"
          class="btn btn-outline min-h-11"
        >
          Mulai Offboarding Lagi
        </.link>
      </section>

      <section :if={@can_appraisal} id="employee-appraisal-history" class="mt-6 space-y-2">
        <h2 class="text-lg font-semibold">Riwayat Appraisal</h2>
        <p :if={@appraisal_history == []} class="text-sm text-base-content/70">
          Belum ada hasil appraisal terbit untuk karyawan ini.
        </p>
        <ul class="space-y-2 text-sm">
          <li
            :for={participant <- @appraisal_history}
            id={"appraisal-history-#{participant.id}"}
            class="flex flex-wrap items-center gap-2 rounded-box bg-base-200/60 p-3"
          >
            <.link
              navigate={~p"/hr/appraisal/#{participant.cycle_id}/peserta/#{participant.id}"}
              class="font-medium hover:underline"
            >
              {participant.cycle.name} ({participant.cycle.year})
            </.link>
            <%= if participant.stage == "diterbitkan" do %>
              <span>Nilai resmi {Hris.Appraisal.format_score(participant.official_score)}</span>
              <span class="badge badge-sm">{participant.category}</span>
            <% else %>
              <span class="badge badge-error badge-outline badge-sm">Tidak dinilai</span>
            <% end %>
            <span :if={participant.rater_employee} class="text-base-content/60">
              penilai {participant.rater_employee.name}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
