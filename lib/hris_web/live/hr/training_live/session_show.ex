defmodule HrisWeb.Hr.TrainingLive.SessionShow do
  @moduledoc """
  Detail sesi pelatihan HR (FR-14 Sprint 16 §4-§6, §9.1):
  peserta terdaftar + daftar tunggu + batal, daftarkan peserta
  tunggal/massal (centang / satu departemen) dengan peringatan
  bentrok yang dikonfirmasi HR, catat kehadiran/nilai/penyelesaian
  (massal bisa), unggah sertifikat masuk dokumen karyawan,
  batalkan peserta/sesi beralasan. Biaya hanya tampil di layar HR
  ini. Mutasi hanya `training.manage` (ditegakkan konteks).
  """
  use HrisWeb, :live_view

  import HrisWeb.TrainingComponents

  alias Hris.{Documents, Employees, Training}
  alias Hris.Training.{Participant, Session}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Training.get_session(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Sesi pelatihan tidak ditemukan.")
         |> redirect(to: ~p"/hr/pelatihan")}

      session ->
        {:ok,
         socket
         |> assign(:page_title, session.catalog.title)
         |> assign(:can_manage, Training.can_manage?(socket.assigns.current_scope.user))
         |> assign(:session, session)
         |> assign(:register_search, "")
         |> assign(:register_department_id, "")
         |> assign(:register_position_id, "")
         |> assign(:register_status, "")
         |> assign(:preselected_id, params["employee_id"])
         |> assign(:departments, Employees.list_departments())
         |> assign(:positions, Employees.list_positions())
         |> assign(:register_results, [])
         |> assign(:pending_conflicts, nil)
         |> assign(:show_cancel_session, false)
         |> assign(:cert_target, nil)
         |> assign(:cert_params, %{})
         |> allow_upload(:certificate_file,
           accept: ~w(.jpg .jpeg .png .webp .pdf),
           max_entries: 1,
           max_file_size: Documents.max_bytes()
         )
         |> load_data()}
    end
  end

  defp load_data(socket) do
    session = Training.get_session!(socket.assigns.session.id)
    participants = Training.list_participants(session.id)

    seat = Enum.filter(participants, &Participant.seat?/1)
    waitlist = Enum.filter(participants, &(&1.status == "daftar_tunggu"))
    cancelled = Enum.filter(participants, &(&1.status in ["batal", "dibatalkan_sesi"]))

    waitlist_ranks =
      waitlist
      |> Enum.with_index(1)
      |> Map.new(fn {participant, rank} -> {participant.id, rank} end)

    active_employee_ids =
      participants
      |> Enum.filter(&Participant.active?/1)
      |> MapSet.new(& &1.employee_id)

    candidates =
      Employees.list_employees(
        active: true,
        search: socket.assigns.register_search,
        department_id: socket.assigns.register_department_id,
        status: socket.assigns.register_status
      )
      |> Enum.filter(fn employee ->
        socket.assigns.register_position_id in ["", nil] or
          to_string(employee.position_id) == socket.assigns.register_position_id
      end)
      |> Enum.reject(fn employee ->
        MapSet.member?(active_employee_ids, employee.id) or
          employee.id == session.trainer_employee_id
      end)

    assign(socket,
      session: session,
      participants: participants,
      seat_participants: seat,
      waitlist_participants: waitlist,
      cancelled_participants: cancelled,
      waitlist_ranks: waitlist_ranks,
      counts: Training.participant_counts(session.id),
      candidates: Enum.take(candidates, 100),
      candidate_count: length(candidates),
      now: Hris.Attendance.utc_now()
    )
  end

  defp user(socket), do: socket.assigns.current_scope.user

  ## Pendaftaran peserta

  @impl true
  def handle_event("filter_register", %{"register" => params}, socket) do
    {:noreply,
     socket
     |> assign(:register_search, params["search"] || "")
     |> assign(:register_department_id, params["department_id"] || "")
     |> assign(:register_position_id, params["position_id"] || "")
     |> assign(:register_status, params["status"] || "")
     |> load_data()}
  end

  def handle_event("register_selected", params, socket) do
    ids = List.wrap(params["employee_ids"] || [])
    register(socket, ids, confirm_conflicts: false)
  end

  def handle_event(
        "register_department",
        %{"bulk" => %{"department_id" => department_id}},
        socket
      ) do
    case Training.register_department(user(socket), socket.assigns.session, department_id) do
      {:ok, results} -> {:noreply, present_register_results(socket, results)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("confirm_conflicts", _params, socket) do
    case socket.assigns.pending_conflicts do
      nil -> {:noreply, socket}
      %{ids: ids} -> register(socket, ids, confirm_conflicts: true)
    end
  end

  def handle_event("dismiss_conflicts", _params, socket) do
    {:noreply, assign(socket, :pending_conflicts, nil)}
  end

  ## Pembatalan peserta / sesi, transisi status

  def handle_event("cancel_participant", %{"cancel" => params}, socket) do
    participant = Training.get_participant(params["participant_id"])

    result =
      participant &&
        Training.cancel_participant(user(socket), participant, params["reason"])

    case result do
      {:ok, _cancelled} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Pendaftaran peserta dibatalkan; daftar tunggu naik otomatis bila kursi kosong."
         )
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Peserta tidak ditemukan.")}
    end
  end

  def handle_event("start_session", _params, socket) do
    transition(socket, &Training.start_session/2, "Sesi ditandai berjalan.")
  end

  def handle_event("complete_session", _params, socket) do
    transition(
      socket,
      &Training.complete_session/2,
      "Sesi ditandai selesai. Peserta belum dicatat kehadirannya tetap berpenanda."
    )
  end

  def handle_event("toggle_cancel_session", _params, socket) do
    {:noreply, assign(socket, :show_cancel_session, not socket.assigns.show_cancel_session)}
  end

  def handle_event("cancel_session", %{"cancel_session" => %{"reason" => reason}}, socket) do
    case Training.cancel_session(user(socket), socket.assigns.session, reason) do
      {:ok, _session} ->
        {:noreply,
         socket
         |> assign(:show_cancel_session, false)
         |> put_flash(
           :info,
           "Sesi dibatalkan; peserta terdaftar dan daftar tunggu sudah dikabari."
         )
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  ## Kehadiran / nilai / penyelesaian

  def handle_event("save_participant", %{"participant" => params}, socket) do
    participant = Training.get_participant(params["id"])
    reason = params["reason"]

    with %Participant{} <- participant,
         {:ok, updated} <-
           Training.record_attendance(
             user(socket),
             participant,
             blank_to_nil(params["attendance"]),
             score: parse_score(params["score"]),
             reason: reason
           ),
         {:ok, _updated} <-
           Training.record_completion(
             user(socket),
             updated,
             blank_to_nil(params["completion"]),
             reason: reason
           ) do
      {:noreply,
       socket
       |> put_flash(:info, "Kehadiran/nilai/penyelesaian #{participant.employee.name} disimpan.")
       |> load_data()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
      _ -> {:noreply, put_flash(socket, :error, "Peserta tidak ditemukan.")}
    end
  end

  def handle_event("bulk_attendance", params, socket) do
    present_ids = List.wrap(params["present_ids"] || [])
    reason = params["bulk_reason"]

    results =
      Training.record_attendance_bulk(user(socket), socket.assigns.session, present_ids,
        reason: reason
      )

    failures = Enum.reject(results, &match?({:ok, _}, &1.result))

    socket = load_data(socket)

    if failures == [] do
      {:noreply,
       put_flash(socket, :info, "Kehadiran massal dicatat untuk #{length(results)} peserta.")}
    else
      names = Enum.map_join(failures, ", ", & &1.employee_name)

      {:noreply,
       put_flash(
         socket,
         :error,
         "Kehadiran sebagian gagal dicatat (#{names}): " <>
           error_message(elem(hd(failures).result, 1))
       )}
    end
  end

  ## Sertifikat

  def handle_event("select_certificate", %{"id" => id}, socket) do
    case Training.get_participant(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Peserta tidak ditemukan.")}

      participant ->
        defaults = Training.certificate_defaults(participant)

        {:noreply,
         socket
         |> assign(:cert_target, participant)
         |> assign(:cert_params, %{
           "title" => defaults.title,
           "expires_on" => defaults.expires_on && Date.to_iso8601(defaults.expires_on),
           "note" => defaults.note
         })}
    end
  end

  def handle_event("cancel_certificate", _params, socket) do
    {:noreply, assign(socket, cert_target: nil, cert_params: %{})}
  end

  def handle_event("validate_certificate", %{"certificate" => params}, socket) do
    {:noreply, assign(socket, :cert_params, params)}
  end

  def handle_event("upload_certificate", %{"certificate" => params}, socket) do
    target = socket.assigns.cert_target

    if is_nil(target) do
      {:noreply, put_flash(socket, :error, "Pilih peserta yang sertifikatnya diunggah dulu.")}
    else
      case consume_file(socket) do
        {:ok, nil, socket} ->
          {:noreply, put_flash(socket, :error, error_message(:document_file_required))}

        {:error, message, socket} ->
          {:noreply, put_flash(socket, :error, message)}

        {:ok, file, socket} ->
          case Training.upload_certificate(user(socket), target, params, file) do
            {:ok, _participant} ->
              {:noreply,
               socket
               |> assign(cert_target: nil, cert_params: %{})
               |> put_flash(
                 :info,
                 "Sertifikat #{target.employee.name} terarsip sebagai dokumen karyawan jenis sertifikat."
               )
               |> load_data()}

            {:error, reason} ->
              {:noreply, put_flash(socket, :error, error_message(reason))}
          end
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/pelatihan">
      <.header>
        {@session.catalog.title}
        <:subtitle>
          {Training.session_when_label(@session)} · {@session.location}
        </:subtitle>
        <:actions>
          <.link
            :if={@can_manage and @session.status in ["terjadwal", "berjalan"]}
            navigate={~p"/hr/pelatihan/sesi/#{@session.id}/edit"}
            id="training-session-edit"
            class="btn btn-outline min-h-11"
          >
            Ubah sesi
          </.link>
        </:actions>
      </.header>

      <section id="training-session-detail" class="rounded-box bg-base-200/60 p-4">
        <div class="flex flex-wrap gap-1">
          <.catalog_badges catalog={@session.catalog} />
          <.session_status_badge
            status={Session.display_status(@session, @now)}
            overdue={Session.overdue?(@session, @now)}
          />
        </div>
        <dl class="mt-3 grid gap-2 text-sm sm:grid-cols-2 lg:grid-cols-4">
          <div>
            <dt class="opacity-70">Pemateri</dt>
            <dd>{trainer_label(@session)}</dd>
          </div>
          <div>
            <dt class="opacity-70">Kapasitas</dt>
            <dd>
              {@counts.seat}/{@session.capacity} terdaftar · {@counts.waitlist} daftar tunggu
            </dd>
          </div>
          <div>
            <dt class="opacity-70">Kehadiran / selesai</dt>
            <dd>
              {@counts.hadir} hadir · {@counts.selesai} selesai · {@counts.belum_dicatat} belum dicatat
            </dd>
          </div>
          <div>
            <dt class="opacity-70">Biaya (hanya HR)</dt>
            <dd>
              Per peserta {Training.format_rupiah(@session.cost_per_participant) || "-"} ·
              Total {Training.format_rupiah(@session.total_cost) || "-"}
            </dd>
          </div>
        </dl>
        <p :if={@session.status == "dibatalkan"} class="mt-2 text-sm">
          Sesi dibatalkan. Alasan: {@session.cancelled_reason}
        </p>

        <div :if={@can_manage} class="mt-4 flex flex-wrap gap-2">
          <button
            :if={@session.status == "terjadwal"}
            type="button"
            phx-click="start_session"
            id="training-session-start"
            class="btn btn-primary btn-outline min-h-11"
          >
            Tandai berjalan
          </button>
          <button
            :if={@session.status in ["terjadwal", "berjalan"]}
            type="button"
            phx-click="complete_session"
            id="training-session-complete"
            class="btn btn-success btn-outline min-h-11"
          >
            Tandai selesai
          </button>
          <button
            :if={@session.status in ["terjadwal", "berjalan"]}
            type="button"
            phx-click="toggle_cancel_session"
            id="training-session-cancel-toggle"
            class="btn btn-error btn-outline min-h-11"
          >
            Batalkan sesi
          </button>
        </div>

        <.form
          :if={@can_manage and @show_cancel_session}
          for={to_form(%{}, as: :cancel_session)}
          id="training-cancel-session-form"
          phx-submit="cancel_session"
          class="mt-3 space-y-2"
        >
          <.input
            name="cancel_session[reason]"
            label="Alasan pembatalan sesi (wajib, tidak dikirim ke email peserta)"
            required
          />
          <button type="submit" class="btn btn-error min-h-11">Ya, batalkan sesi</button>
        </.form>
      </section>

      <section
        :if={@can_manage and @session.status in ["terjadwal", "berjalan"]}
        id="training-register"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">Daftarkan Peserta</h2>
        <p class="pb-3 text-sm opacity-80">
          Centang satu atau banyak karyawan aktif, atau daftarkan satu departemen sekaligus.
          Kursi penuh masuk daftar tunggu berurutan. Bentrok shift/sesi/cuti diperingatkan
          dan perlu konfirmasi Anda, tidak memblokir.
        </p>

        <.form
          for={to_form(%{}, as: :register)}
          id="training-register-filter"
          phx-change="filter_register"
          class="grid gap-3 pb-3 sm:grid-cols-2 lg:grid-cols-4"
        >
          <.input
            name="register[search]"
            value={@register_search}
            label="Cari nama/kode karyawan"
            phx-debounce="300"
          />
          <.input
            name="register[department_id]"
            value={@register_department_id}
            type="select"
            label="Filter departemen"
            prompt="Semua departemen"
            options={for department <- @departments, do: {department.name, department.id}}
          />
        </.form>

        <.form
          for={to_form(%{}, as: :register_selected)}
          id="training-register-form"
          phx-submit="register_selected"
        >
          <div class="max-h-80 space-y-1 overflow-y-auto rounded-box bg-base-100 p-2">
            <label
              :for={employee <- @candidates}
              class="flex min-h-11 items-center gap-2 rounded px-2 text-sm hover:bg-base-200"
            >
              <input
                type="checkbox"
                name="employee_ids[]"
                value={employee.id}
                checked={to_string(employee.id) == @preselected_id}
                class="checkbox checkbox-primary"
              />
              <span class="font-medium">{employee.name}</span>
              <span class="opacity-70">
                {employee.employee_code}
                <span :if={employee.department}>· {employee.department.name}</span>
                <span :if={employee.position}>· {employee.position.name}</span>
              </span>
            </label>
            <p :if={@candidates == []} class="p-2 text-sm opacity-70">
              Tidak ada karyawan aktif yang bisa didaftarkan pada filter ini
              (yang sudah terdaftar/pemateri tidak ditampilkan).
            </p>
          </div>
          <p :if={@candidate_count > length(@candidates)} class="pt-1 text-sm opacity-70">
            Menampilkan {length(@candidates)} dari {@candidate_count} karyawan; persempit dengan pencarian/filter.
          </p>
          <button type="submit" id="training-register-submit" class="btn btn-primary mt-3 min-h-11">
            Daftarkan yang dipilih
          </button>
        </.form>

        <.form
          for={to_form(%{}, as: :bulk)}
          id="training-register-department-form"
          phx-submit="register_department"
          class="mt-4 flex flex-wrap items-end gap-2"
        >
          <.input
            name="bulk[department_id]"
            value=""
            type="select"
            label="Atau daftarkan satu departemen"
            prompt="Pilih departemen"
            options={for department <- @departments, do: {department.name, department.id}}
            required
          />
          <button
            type="submit"
            id="training-register-department-submit"
            class="btn btn-outline min-h-11"
          >
            Daftarkan departemen
          </button>
        </.form>

        <div
          :if={@pending_conflicts}
          id="training-conflict-confirmation"
          class="mt-4 rounded-box bg-warning/15 p-3"
        >
          <h3 class="font-semibold">Peringatan bentrok — konfirmasi pendaftaran?</h3>
          <ul class="mt-2 space-y-2 text-sm">
            <li :for={item <- @pending_conflicts.items}>
              <span class="font-medium">{item.employee_name}</span>
              <ul class="list-disc ps-5">
                <li :for={message <- item.messages}>{message}</li>
              </ul>
            </li>
          </ul>
          <p class="mt-2 text-sm">
            Pendaftaran tetap bisa dilanjutkan; peringatan yang dikonfirmasi tercatat
            di baris peserta. Shift, absensi, dan cuti tidak diubah.
          </p>
          <div class="mt-3 flex flex-wrap gap-2">
            <button
              type="button"
              phx-click="confirm_conflicts"
              id="training-confirm-conflicts"
              class="btn btn-warning min-h-11"
            >
              Tetap daftarkan
            </button>
            <button type="button" phx-click="dismiss_conflicts" class="btn btn-ghost min-h-11">
              Batalkan pendaftaran ini
            </button>
          </div>
        </div>

        <ul
          :if={@register_results != []}
          id="training-register-results"
          class="mt-4 space-y-1 text-sm"
        >
          <li :for={entry <- @register_results}>
            <span class="font-medium">{entry.employee_name}</span>: {register_result_label(
              entry.result
            )}
          </li>
        </ul>
      </section>

      <section id="training-participants" class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">
          Peserta Terdaftar <span class="badge badge-primary">{length(@seat_participants)}</span>
          <span :if={@counts.belum_dicatat > 0} class="badge badge-warning">
            {@counts.belum_dicatat} kehadiran belum dicatat
          </span>
        </h2>

        <.form
          :if={@can_manage and @seat_participants != []}
          for={to_form(%{}, as: :bulk_attendance)}
          id="training-bulk-attendance-form"
          phx-submit="bulk_attendance"
          class="mb-4 rounded-box bg-base-100 p-3"
        >
          <h3 class="pb-2 text-sm font-semibold">Kehadiran massal</h3>
          <p class="pb-2 text-sm opacity-80">
            Centang yang hadir; peserta terdaftar lain dicatat tidak hadir.
          </p>
          <div class="grid gap-1 sm:grid-cols-2">
            <label
              :for={participant <- @seat_participants}
              class="flex min-h-11 items-center gap-2 text-sm"
            >
              <input
                type="checkbox"
                name="present_ids[]"
                value={participant.id}
                checked={participant.attendance == "hadir"}
                class="checkbox checkbox-primary"
              />
              {participant.employee.name}
            </label>
          </div>
          <div class="mt-2 flex flex-wrap items-end gap-2">
            <.input
              name="bulk_reason"
              value=""
              label="Alasan koreksi (wajib bila sesi sudah selesai)"
            />
            <button
              type="submit"
              id="training-bulk-attendance-submit"
              class="btn btn-primary min-h-11"
            >
              Catat kehadiran massal
            </button>
          </div>
        </.form>

        <p :if={@seat_participants == []} class="text-sm">Belum ada peserta terdaftar.</p>

        <div class="space-y-3">
          <article
            :for={participant <- @seat_participants}
            id={"training-participant-#{participant.id}"}
            class="rounded-box bg-base-100 p-3 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-start justify-between gap-2">
              <div>
                <h3 class="font-semibold">
                  {participant.employee.name}
                  <span :if={not participant.employee.active} class="badge badge-error badge-outline">
                    Karyawan nonaktif
                  </span>
                </h3>
                <p class="text-sm opacity-70">
                  {participant.employee.employee_code}
                  <span :if={participant.employee.department}>
                    · {participant.employee.department.name}
                  </span>
                  <span :if={participant.employee.position}>
                    · {participant.employee.position.name}
                  </span>
                </p>
              </div>
              <.participant_status_badge participant={participant} />
            </div>

            <p :if={participant.conflict_note} class="mt-1 text-sm text-warning-content">
              <span class="badge badge-warning badge-outline">Bentrok dikonfirmasi HR</span>
              {participant.conflict_note}
            </p>

            <.form
              :if={@can_manage}
              for={to_form(%{}, as: :participant)}
              id={"training-participant-form-#{participant.id}"}
              phx-submit="save_participant"
              class="mt-3 grid gap-2 sm:grid-cols-2 lg:grid-cols-5"
            >
              <input type="hidden" name="participant[id]" value={participant.id} />
              <.input
                name="participant[attendance]"
                value={participant.attendance || ""}
                type="select"
                label="Kehadiran"
                options={[
                  {"Belum dicatat", ""},
                  {"Hadir", "hadir"},
                  {"Tidak hadir", "tidak_hadir"}
                ]}
              />
              <.input
                name="participant[score]"
                value={participant.score}
                type="number"
                min="0"
                max="100"
                label="Nilai (0-100, opsional)"
              />
              <.input
                name="participant[completion]"
                value={participant.completion || ""}
                type="select"
                label="Penyelesaian"
                options={[
                  {"Belum dicatat", ""},
                  {"Selesai", "selesai"},
                  {"Tidak selesai", "tidak_selesai"}
                ]}
              />
              <.input
                name="participant[reason]"
                value=""
                label="Alasan (koreksi/tidak selesai)"
              />
              <div class="flex items-end">
                <button type="submit" class="btn btn-primary min-h-11 w-full">Simpan</button>
              </div>
            </.form>

            <dl :if={not @can_manage} class="mt-2 grid grid-cols-3 gap-2 text-sm">
              <div>
                <dt class="opacity-70">Kehadiran</dt>
                <dd>{Participant.attendance_label(participant.attendance)}</dd>
              </div>
              <div>
                <dt class="opacity-70">Nilai</dt>
                <dd>{participant.score || "-"}</dd>
              </div>
              <div>
                <dt class="opacity-70">Penyelesaian</dt>
                <dd>{Participant.completion_label(participant.completion)}</dd>
              </div>
            </dl>

            <div
              :if={@session.catalog.has_certificate and participant.completion == "selesai"}
              class="mt-3 flex flex-wrap items-center gap-2 text-sm"
            >
              <% document = Training.current_certificate_document(participant) %>
              <a
                :if={document}
                href={"/dokumen/#{document.id}"}
                id={"training-certificate-link-#{participant.id}"}
                class="btn btn-outline btn-sm min-h-11"
              >
                <.icon name="hero-document-check" class="size-4" /> Lihat sertifikat
                <span :if={document.expires_on}>
                  (kedaluwarsa {Calendar.strftime(document.expires_on, "%d/%m/%Y")})
                </span>
              </a>
              <span :if={is_nil(document)} class="badge badge-warning">
                Sertifikat belum diarsipkan
              </span>
              <button
                :if={@can_manage}
                type="button"
                phx-click="select_certificate"
                phx-value-id={participant.id}
                id={"training-certificate-upload-#{participant.id}"}
                class="btn btn-primary btn-outline btn-sm min-h-11"
              >
                {if document, do: "Unggah ulang sertifikat", else: "Unggah sertifikat"}
              </button>
            </div>

            <.form
              :if={@can_manage and participant.status == "terdaftar"}
              for={to_form(%{}, as: :cancel)}
              id={"training-cancel-participant-#{participant.id}"}
              phx-submit="cancel_participant"
              class="mt-3 flex flex-wrap items-end gap-2"
            >
              <input type="hidden" name="cancel[participant_id]" value={participant.id} />
              <.input name="cancel[reason]" value="" label="Alasan pembatalan peserta" required />
              <button type="submit" class="btn btn-error btn-outline min-h-11">
                Batalkan peserta
              </button>
            </.form>

            <details :if={participant.history != []} class="mt-3 text-sm">
              <summary class="flex min-h-11 cursor-pointer items-center font-medium">
                Riwayat peserta
              </summary>
              <ol class="space-y-1 ps-4">
                <li :for={history <- participant.history}>
                  {Hris.Training.ParticipantHistory.action_label(history.action)}
                  <span :if={history.detail}>— {history.detail}</span>
                  <span :if={history.reason}>(alasan: {history.reason})</span>
                  <span class="opacity-60">
                    · {Training.format_datetime(history.inserted_at)} WIB
                    <span :if={history.actor}>· {history.actor.email}</span>
                  </span>
                </li>
              </ol>
            </details>
          </article>
        </div>
      </section>

      <section
        :if={@cert_target}
        id="training-certificate-form-section"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="pb-2 font-semibold">
          Unggah Sertifikat — {@cert_target.employee.name}
        </h2>
        <p class="pb-3 text-sm opacity-80">
          Berkas jpg/png/webp/PDF maks 10 MB masuk dokumen karyawan jenis sertifikat
          (storage private). Unggah ulang mengganti versi seri yang sama.
        </p>
        <.form
          for={to_form(@cert_params, as: :certificate)}
          id="training-certificate-form"
          phx-change="validate_certificate"
          phx-submit="upload_certificate"
          class="space-y-3"
        >
          <.input name="certificate[title]" value={@cert_params["title"]} label="Judul dokumen" />
          <.input
            name="certificate[expires_on]"
            value={@cert_params["expires_on"]}
            type="date"
            label="Tanggal kedaluwarsa (dari masa berlaku katalog, bisa dikoreksi)"
          />
          <.input name="certificate[note]" value={@cert_params["note"]} label="Catatan" />
          <div>
            <label class="label" for={@uploads.certificate_file.ref}>
              <span class="label-text">Berkas sertifikat</span>
            </label>
            <.live_file_input upload={@uploads.certificate_file} class="file-input min-h-11" />
            <p :for={entry <- @uploads.certificate_file.entries} class="mt-1 text-sm">
              {entry.client_name}
              <span
                :for={err <- upload_errors(@uploads.certificate_file, entry)}
                class="text-error"
              >
                {upload_error_label(err)}
              </span>
            </p>
          </div>
          <div class="flex flex-wrap gap-2">
            <button type="submit" id="training-certificate-submit" class="btn btn-primary min-h-11">
              Arsipkan sertifikat
            </button>
            <button type="button" phx-click="cancel_certificate" class="btn btn-ghost min-h-11">
              Batal
            </button>
          </div>
        </.form>
      </section>

      <section id="training-waitlist" class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">
          Daftar Tunggu <span class="badge badge-warning">{length(@waitlist_participants)}</span>
        </h2>
        <p :if={@waitlist_participants == []} class="text-sm">Tidak ada peserta di daftar tunggu.</p>
        <div class="space-y-2">
          <article
            :for={participant <- @waitlist_participants}
            id={"training-waitlist-#{participant.id}"}
            class="rounded-box bg-base-100 p-3 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <span class="font-semibold">{participant.employee.name}</span>
                <span :if={not participant.employee.active} class="badge badge-error badge-outline">
                  Karyawan nonaktif — dilewati promosi
                </span>
                <p class="text-sm opacity-70">
                  {participant.employee.employee_code}
                  <span :if={participant.employee.department}>
                    · {participant.employee.department.name}
                  </span>
                </p>
              </div>
              <.participant_status_badge
                participant={participant}
                waitlist_rank={@waitlist_ranks[participant.id]}
              />
            </div>
            <.form
              :if={@can_manage}
              for={to_form(%{}, as: :cancel)}
              id={"training-cancel-waitlist-#{participant.id}"}
              phx-submit="cancel_participant"
              class="mt-2 flex flex-wrap items-end gap-2"
            >
              <input type="hidden" name="cancel[participant_id]" value={participant.id} />
              <.input name="cancel[reason]" value="" label="Alasan pembatalan" required />
              <button type="submit" class="btn btn-error btn-outline min-h-11">
                Batalkan dari daftar tunggu
              </button>
            </.form>
          </article>
        </div>
      </section>

      <section :if={@cancelled_participants != []} class="rounded-box bg-base-200/60 p-4">
        <h2 class="pb-3 font-semibold">Peserta Batal</h2>
        <ul class="space-y-1 text-sm">
          <li
            :for={participant <- @cancelled_participants}
            class="flex min-h-11 flex-wrap items-center gap-2"
          >
            <span class="font-medium">{participant.employee.name}</span>
            <.participant_status_badge participant={participant} />
            <span :if={participant.cancelled_reason} class="opacity-70">
              Alasan: {participant.cancelled_reason}
            </span>
          </li>
        </ul>
      </section>

      <.link navigate={~p"/hr/pelatihan"} class="btn btn-ghost min-h-11">
        ← Kembali ke Pelatihan
      </.link>
    </Layouts.app>
    """
  end

  defp register(socket, ids, opts) do
    if ids == [] do
      {:noreply, put_flash(socket, :error, "Pilih minimal satu karyawan untuk didaftarkan.")}
    else
      results = Training.register_participants(user(socket), socket.assigns.session, ids, opts)
      {:noreply, present_register_results(socket, results)}
    end
  end

  # Hasil per karyawan; yang bentrok ditahan untuk konfirmasi HR
  # (peringatan tidak memblokir, keputusan tercatat).
  defp present_register_results(socket, results) do
    conflict_results =
      Enum.filter(results, fn %{result: result} ->
        match?({:error, {:conflicts, _}}, result)
      end)

    pending =
      if conflict_results == [] do
        nil
      else
        %{
          ids: Enum.map(conflict_results, & &1.employee_id),
          items:
            Enum.map(conflict_results, fn %{
                                            employee_name: name,
                                            result: {:error, {:conflicts, conflicts}}
                                          } ->
              %{employee_name: name, messages: Enum.map(conflicts, & &1.message)}
            end)
        }
      end

    registered = Enum.count(results, &match?({:ok, %{status: "terdaftar"}}, &1.result))
    waitlisted = Enum.count(results, &match?({:ok, %{status: "daftar_tunggu"}}, &1.result))

    socket
    |> assign(:register_results, results)
    |> assign(:pending_conflicts, pending)
    |> put_flash(
      :info,
      "Pendaftaran diproses: #{registered} terdaftar, #{waitlisted} daftar tunggu" <>
        if(pending, do: ", #{length(pending.ids)} menunggu konfirmasi bentrok.", else: ".")
    )
    |> load_data()
  end

  defp transition(socket, fun, message) do
    case fun.(user(socket), socket.assigns.session) do
      {:ok, _session} -> {:noreply, socket |> put_flash(:info, message) |> load_data()}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: value

  defp parse_score(""), do: nil
  defp parse_score(nil), do: nil

  defp parse_score(value) do
    case Integer.parse(to_string(value)) do
      {score, ""} -> score
      _ -> :invalid
    end
  end

  defp consume_file(socket) do
    upload = socket.assigns.uploads.certificate_file

    cond do
      upload.entries == [] ->
        {:ok, nil, socket}

      Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "Berkas tidak valid: jpg/png/webp atau PDF, maks 10 MB.", socket}

      true ->
        [file] =
          consume_uploaded_entries(socket, :certificate_file, fn %{path: path}, entry ->
            {:ok,
             %{
               binary: File.read!(path),
               content_type: entry.client_type,
               filename: entry.client_name
             }}
          end)

        {:ok, file, socket}
    end
  end

  defp trainer_label(session) do
    parts =
      [session.trainer_employee && session.trainer_employee.name, session.trainer_name]
      |> Enum.reject(&is_nil/1)

    case parts do
      [] -> "-"
      _ -> Enum.join(parts, " · ")
    end
  end

  defp register_result_label({:ok, %Participant{status: "terdaftar"}}), do: "terdaftar"

  defp register_result_label({:ok, %Participant{status: "daftar_tunggu"} = participant}),
    do: "daftar tunggu urutan ke-#{Training.waitlist_rank(participant)}"

  defp register_result_label({:error, {:conflicts, _conflicts}}),
    do: "menunggu konfirmasi bentrok"

  defp register_result_label({:error, reason}), do: "ditolak: #{error_message(reason)}"

  defp upload_error_label(:too_large), do: "berkas melebihi 10 MB"
  defp upload_error_label(:not_accepted), do: "format tidak diterima"
  defp upload_error_label(_other), do: "berkas tidak valid"
end
