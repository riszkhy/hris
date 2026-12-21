defmodule HrisWeb.Hr.AppraisalLive.Show do
  @moduledoc """
  Detail siklus appraisal HR (FR-13 Sprint 15): peserta per tahap
  + filter, panel progres, distribusi kategori, aksi
  buka/kalibrasi/terbit massal/tutup, tambah peserta manual,
  unduh laporan `reports.export_appraisal`. Nilai peserta tampil
  di sini hanya untuk pemegang appraisal.view/manage.
  """
  use HrisWeb, :live_view

  import HrisWeb.AppraisalComponents
  import HrisWeb.ReportExportComponents

  alias Hris.{Appraisal, Authorization, Employees}
  alias Hris.Appraisal.Participant

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.get_cycle(user, id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Siklus appraisal tidak ditemukan.")
         |> push_navigate(to: ~p"/hr/appraisal")}

      cycle ->
        {:ok,
         socket
         |> assign(:page_title, cycle.name)
         |> assign(:cycle, cycle)
         |> assign(:can_manage, Appraisal.can_manage?(user))
         |> assign(:can_export, Authorization.can?(user, "reports.export_appraisal"))
         |> assign(:departments, Employees.list_departments())
         |> assign(:templates, Appraisal.list_templates(user))
         |> assign(:filters, %{
           "department_id" => "",
           "status" => "",
           "stage" => "",
           "category" => "",
           "search" => ""
         })
         |> assign_cycle_form()
         |> assign_aspect_rows()
         |> load_participants()}
    end
  end

  defp load_participants(socket) do
    cycle = socket.assigns.cycle

    socket
    |> assign(
      :participants,
      Appraisal.list_participants(
        socket.assigns.current_scope.user,
        cycle,
        socket.assigns.filters
      )
    )
    |> assign(:progress, Appraisal.progress(cycle))
    |> assign(:distribution, Appraisal.distribution(cycle.id))
    |> assign(:addable, Appraisal.addable_employees(cycle))
  end

  defp reload_cycle(socket) do
    cycle = Appraisal.get_cycle(socket.assigns.current_scope.user, socket.assigns.cycle.id)

    socket
    |> assign(:cycle, cycle)
    |> assign_cycle_form()
    |> assign_aspect_rows()
    |> load_participants()
  end

  defp assign_cycle_form(socket, params \\ nil) do
    cycle = socket.assigns.cycle

    defaults = %{
      "name" => cycle.name,
      "year" => to_string(cycle.year),
      "template_id" => cycle.template_id && to_string(cycle.template_id),
      "goals_weight" => to_string(cycle.goals_weight),
      "aspects_weight" => to_string(cycle.aspects_weight),
      "period_start" => date_value(cycle.period_start),
      "period_end" => date_value(cycle.period_end),
      "goals_deadline" => date_value(cycle.goals_deadline),
      "self_deadline" => date_value(cycle.self_deadline),
      "supervisor_deadline" => date_value(cycle.supervisor_deadline),
      "calibration_deadline" => date_value(cycle.calibration_deadline)
    }

    assign(socket, :cycle_form, to_form(params || defaults, as: :cycle))
  end

  defp date_value(nil), do: ""
  defp date_value(date), do: Date.to_iso8601(date)

  defp assign_aspect_rows(socket) do
    rows =
      Enum.map(socket.assigns.cycle.aspects, fn aspect ->
        %{
          "name" => aspect.name,
          "description" => aspect.description || "",
          "weight" => to_string(aspect.weight)
        }
      end)

    assign(socket, :aspect_rows, rows)
  end

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply, socket |> assign(:filters, filters) |> load_participants()}
  end

  def handle_event("open_cycle", _params, socket) do
    act(
      socket,
      &Appraisal.open_cycle(&1, socket.assigns.cycle),
      "Siklus dibuka; peserta dan penilai ter-snapshot."
    )
  end

  def handle_event("start_calibration", _params, socket) do
    act(
      socket,
      &Appraisal.start_calibration(&1, socket.assigns.cycle),
      "Siklus masuk kalibrasi; pengisian diri/atasan terkunci (susulan per peserta)."
    )
  end

  def handle_event("publish_cycle", _params, socket) do
    act(
      socket,
      &Appraisal.publish_cycle(&1, socket.assigns.cycle),
      "Hasil peserta yang selesai kalibrasi diterbitkan massal."
    )
  end

  def handle_event("close_cycle", _params, socket) do
    act(socket, &Appraisal.close_cycle(&1, socket.assigns.cycle), "Siklus ditutup.")
  end

  def handle_event("delete_cycle", _params, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.delete_cycle(user, socket.assigns.cycle) do
      {:ok, _cycle} ->
        {:noreply,
         socket
         |> put_flash(:info, "Siklus draf dihapus.")
         |> push_navigate(to: ~p"/hr/appraisal")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("update_cycle", %{"cycle" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.update_cycle(user, socket.assigns.cycle, params) do
      {:ok, _cycle} ->
        {:noreply, socket |> put_flash(:info, "Siklus diperbarui.") |> reload_cycle()}

      {:error, reason} ->
        {:noreply,
         socket |> put_flash(:error, error_message(reason)) |> assign_cycle_form(params)}
    end
  end

  def handle_event("update_aspects", %{"aspects" => aspects}, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.update_cycle_aspects(user, socket.assigns.cycle, aspects) do
      {:ok, _cycle} ->
        {:noreply, socket |> put_flash(:info, "Aspek siklus diperbarui.") |> reload_cycle()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("add_participant", %{"employee_id" => employee_id}, socket) do
    user = socket.assigns.current_scope.user

    case Appraisal.add_participant(user, socket.assigns.cycle, employee_id) do
      {:ok, participant} ->
        {:noreply,
         socket
         |> put_flash(:info, "Peserta #{participant.employee.name} ditambahkan manual.")
         |> load_participants()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp act(socket, fun, success_message) do
    user = socket.assigns.current_scope.user

    case fun.(user) do
      {:ok, _cycle} ->
        {:noreply, socket |> put_flash(:info, success_message) |> reload_cycle()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/appraisal">
      <.header>
        {@cycle.name}
        <:subtitle>
          Tahun {@cycle.year} · template {(@cycle.template && @cycle.template.name) || "-"} ·
          bobot goals {@cycle.goals_weight}% / aspek {@cycle.aspects_weight}%
        </:subtitle>
        <:actions>
          <.cycle_status_badge status={@cycle.status} />
          <.report_export_button
            :if={@can_export and @cycle.status != "draf"}
            id="unduh-laporan-appraisal"
            report="appraisal"
            datasets={[{"hasil", "Hasil per Peserta"}, {"distribusi", "Distribusi Kategori"}]}
            params={
              Map.merge(
                %{"cycle_id" => @cycle.id},
                Map.take(@filters, ["department_id", "status", "category"])
              )
            }
            pdf_note="PDF hanya distribusi kategori + ringkasan progres; rincian per peserta di CSV/XLSX."
          />
          <.link navigate={~p"/hr/appraisal"} class="btn btn-ghost min-h-11">Kembali</.link>
        </:actions>
      </.header>

      <section class="space-y-3 rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Progres Siklus</h2>
        <.progress_summary progress={@progress} />
        <dl class="grid gap-2 text-sm sm:grid-cols-2 lg:grid-cols-4">
          <div>
            <dt class="text-base-content/60">Batas goals</dt>
            <dd>{date_label(@cycle.goals_deadline)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Batas penilaian diri</dt>
            <dd>{date_label(@cycle.self_deadline)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Batas penilaian atasan</dt>
            <dd>{date_label(@cycle.supervisor_deadline)}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Batas kalibrasi</dt>
            <dd>{date_label(@cycle.calibration_deadline)}</dd>
          </div>
        </dl>

        <div :if={@can_manage} class="flex flex-wrap gap-2">
          <button
            :if={@cycle.status == "draf"}
            type="button"
            phx-click="open_cycle"
            id="open-cycle"
            data-confirm="Buka siklus? Semua karyawan aktif jadi peserta dan aspek terkunci."
            class="btn btn-primary min-h-11"
          >
            Buka Siklus
          </button>
          <button
            :if={@cycle.status == "berjalan"}
            type="button"
            phx-click="start_calibration"
            id="start-calibration"
            data-confirm="Masuk kalibrasi? Pengisian diri/atasan terkunci kecuali susulan per peserta."
            class="btn btn-primary min-h-11"
          >
            Masuk Kalibrasi
          </button>
          <button
            :if={@cycle.status == "kalibrasi"}
            type="button"
            phx-click="publish_cycle"
            id="publish-cycle"
            data-confirm="Terbitkan massal hasil peserta yang selesai kalibrasi?"
            class="btn btn-primary min-h-11"
          >
            Terbitkan Massal
          </button>
          <button
            :if={@cycle.status == "diterbitkan"}
            type="button"
            phx-click="close_cycle"
            id="close-cycle"
            data-confirm="Tutup siklus? Semua hasil menjadi riwayat baca-saja."
            class="btn btn-primary min-h-11"
          >
            Tutup Siklus
          </button>
          <button
            :if={@cycle.status == "draf"}
            type="button"
            phx-click="delete_cycle"
            id="delete-cycle"
            data-confirm="Hapus siklus draf ini?"
            class="btn btn-outline btn-error min-h-11"
          >
            Hapus Draf
          </button>
        </div>
      </section>

      <details
        :if={@can_manage and @cycle.status in ["draf", "berjalan", "kalibrasi"]}
        class="rounded-box bg-base-200/60 p-4"
      >
        <summary class="min-h-11 cursor-pointer font-semibold">
          {if @cycle.status == "draf", do: "Ubah Siklus & Aspek", else: "Ubah Batas Waktu"}
        </summary>
        <.form
          for={@cycle_form}
          id="cycle-edit-form"
          phx-submit="update_cycle"
          class="mt-3 space-y-3"
        >
          <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:name]}
              label="Nama siklus"
              required
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:year]}
              type="number"
              label="Tahun"
              required
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:template_id]}
              type="select"
              label="Template"
              options={for template <- @templates, do: {template.name, template.id}}
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:goals_weight]}
              type="number"
              label="Bobot goals %"
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:aspects_weight]}
              type="number"
              label="Bobot aspek %"
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:period_start]}
              type="date"
              label="Periode mulai"
            />
            <.input
              :if={@cycle.status == "draf"}
              field={@cycle_form[:period_end]}
              type="date"
              label="Periode selesai"
            />
            <.input field={@cycle_form[:goals_deadline]} type="date" label="Batas goals" />
            <.input field={@cycle_form[:self_deadline]} type="date" label="Batas penilaian diri" />
            <.input
              field={@cycle_form[:supervisor_deadline]}
              type="date"
              label="Batas penilaian atasan"
            />
            <.input field={@cycle_form[:calibration_deadline]} type="date" label="Batas kalibrasi" />
          </div>
          <button type="submit" class="btn btn-primary min-h-11">Simpan Siklus</button>
        </.form>

        <.form
          :if={@cycle.status == "draf"}
          for={%{}}
          id="cycle-aspects-form"
          phx-submit="update_aspects"
          class="mt-4 space-y-2"
        >
          <h3 class="font-medium">Aspek salinan siklus (terkunci sesudah dibuka)</h3>
          <div
            :for={{row, index} <- Enum.with_index(@aspect_rows)}
            class="grid gap-2 sm:grid-cols-[1fr_1fr_7rem]"
          >
            <input
              type="text"
              name={"aspects[#{index}][name]"}
              value={row["name"]}
              class="input input-bordered min-h-11"
              aria-label={"Nama aspek #{index + 1}"}
            />
            <input
              type="text"
              name={"aspects[#{index}][description]"}
              value={row["description"]}
              class="input input-bordered min-h-11"
              aria-label={"Deskripsi aspek #{index + 1}"}
            />
            <input
              type="number"
              name={"aspects[#{index}][weight]"}
              value={row["weight"]}
              min="0"
              max="100"
              class="input input-bordered min-h-11"
              aria-label={"Bobot aspek #{index + 1}"}
            />
          </div>
          <button type="submit" class="btn btn-outline min-h-11">Simpan Aspek</button>
        </.form>
      </details>

      <section
        :if={@distribution != []}
        id="appraisal-distribution"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Distribusi Kategori (terbit)</h2>
        <ul class="grid gap-2 text-sm sm:grid-cols-2 lg:grid-cols-3">
          <li :for={row <- @distribution} class="flex items-center justify-between gap-2">
            <span>{row.department} · {row.category}</span>
            <span class="badge badge-outline">{row.count}</span>
          </li>
        </ul>
      </section>

      <section
        :if={@can_manage and @cycle.status == "berjalan"}
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Tambah Peserta Manual</h2>
        <.form
          for={%{}}
          id="add-participant-form"
          phx-submit="add_participant"
          class="flex flex-wrap gap-2"
        >
          <select
            name="employee_id"
            class="select select-bordered min-h-11"
            required
            aria-label="Karyawan"
          >
            <option value="">Pilih karyawan aktif</option>
            <option :for={employee <- @addable} value={employee.id}>
              {employee.name} ({employee.employee_code})
            </option>
          </select>
          <button type="submit" class="btn btn-outline min-h-11">Tambah Peserta</button>
        </.form>
      </section>

      <section class="space-y-3">
        <h2 class="text-lg font-semibold">Peserta</h2>
        <.form
          for={%{}}
          id="participant-filters"
          phx-change="filter"
          class="grid gap-2 sm:grid-cols-2 lg:grid-cols-5"
        >
          <select
            name="filters[department_id]"
            class="select select-bordered min-h-11"
            aria-label="Departemen"
          >
            <option value="">Semua departemen</option>
            <option
              :for={department <- @departments}
              value={department.id}
              selected={@filters["department_id"] == to_string(department.id)}
            >
              {department.name}
            </option>
          </select>
          <select name="filters[status]" class="select select-bordered min-h-11" aria-label="Status">
            <option value="">Semua status</option>
            <option
              :for={status <- ~w(tetap kontrak harian)}
              value={status}
              selected={@filters["status"] == status}
            >
              {status_label(status)}
            </option>
          </select>
          <select name="filters[stage]" class="select select-bordered min-h-11" aria-label="Tahap">
            <option value="">Semua tahap</option>
            <option
              :for={stage <- Appraisal.stages()}
              value={stage}
              selected={@filters["stage"] == stage}
            >
              {Participant.stage_label(stage)}
            </option>
          </select>
          <select
            name="filters[category]"
            class="select select-bordered min-h-11"
            aria-label="Kategori"
          >
            <option value="">Semua kategori</option>
            <option
              :for={category <- Appraisal.categories()}
              value={category}
              selected={@filters["category"] == category}
            >
              {category}
            </option>
          </select>
          <input
            type="search"
            name="filters[search]"
            value={@filters["search"]}
            placeholder="Cari nama/kode"
            class="input input-bordered min-h-11"
            aria-label="Cari peserta"
          />
        </.form>

        <p :if={@participants == []} id="participant-list-empty" class="text-sm text-base-content/70">
          {if @cycle.status == "draf",
            do: "Peserta di-snapshot saat siklus dibuka.",
            else: "Tidak ada peserta sesuai filter."}
        </p>

        <%!-- Kartu mobile --%>
        <div class="space-y-2 md:hidden">
          <article
            :for={participant <- @participants}
            id={"participant-card-#{participant.id}"}
            class="space-y-1 rounded-box bg-base-200/60 p-3 text-sm"
          >
            <.link
              navigate={~p"/hr/appraisal/#{@cycle.id}/peserta/#{participant.id}"}
              class="font-semibold hover:underline"
            >
              {participant.employee.name}
            </.link>
            <p class="text-base-content/70">
              {participant.employee.employee_code} · {status_label(
                participant.employee_status_snapshot
              )} · {participant.department_name_snapshot || "-"}
            </p>
            <p class="flex flex-wrap gap-1">
              <.stage_badge stage={participant.stage} />
              <.category_badge category={participant.category} />
              <span :if={participant.without_supervisor} class="badge badge-warning badge-sm">Tanpa atasan</span>
              <span
                :if={participant.self_skipped_without_account}
                class="badge badge-outline badge-sm"
              >Diri dilewati</span>
            </p>
            <p :if={participant.official_score}>
              Nilai resmi {Appraisal.format_score(participant.official_score)}
            </p>
          </article>
        </div>

        <%!-- Tabel desktop --%>
        <div class="hidden overflow-x-auto md:block">
          <table class="table" id="participant-table">
            <thead>
              <tr>
                <th>Karyawan</th>
                <th>Status</th>
                <th>Departemen</th>
                <th>Penilai</th>
                <th>Tahap</th>
                <th>Nilai terhitung</th>
                <th>Nilai resmi</th>
                <th>Kategori</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={participant <- @participants} id={"participant-#{participant.id}"}>
                <td>
                  <.link
                    navigate={~p"/hr/appraisal/#{@cycle.id}/peserta/#{participant.id}"}
                    class="font-medium hover:underline"
                  >
                    {participant.employee.name}
                  </.link>
                  <span class="block text-xs text-base-content/60">
                    {participant.employee.employee_code}
                    <span :if={participant.added_manually}>· ditambah manual</span>
                  </span>
                </td>
                <td>{status_label(participant.employee_status_snapshot)}</td>
                <td>{participant.department_name_snapshot || "-"}</td>
                <td>
                  {(participant.rater_employee && participant.rater_employee.name) || "HR"}
                  <span :if={participant.without_supervisor} class="badge badge-warning badge-sm">Tanpa atasan</span>
                </td>
                <td><.stage_badge stage={participant.stage} /></td>
                <td>{Appraisal.format_score(participant.computed_score)}</td>
                <td>{Appraisal.format_score(participant.official_score)}</td>
                <td><.category_badge category={participant.category} /></td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp date_label(nil), do: "—"
  defp date_label(date), do: Hris.Notifications.Templates.format_date(date)
end
