defmodule HrisWeb.Hr.K3Live.Show do
  @moduledoc """
  Detail laporan K3 HR (FR-19 Sprint 21): `/hr/k3/:id`, live_session
  k3.view/manage, otorisasi matriks `Hris.Safety.access/2` di mount
  (URL langsung tanpa hak ditolak server-side). k3.view hanya
  ringkasan; k3.manage/investigator rincian korban/foto/pelapor/
  saksi + triase/investigasi/CAPA/verifikasi/tutup.
  """
  use HrisWeb, :live_view

  import HrisWeb.K3Components

  alias Hris.{Attendance, Documents, Safety}
  alias Hris.Safety.{CorrectiveAction, Investigation, Person, Report, Victim}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_scope.user

    case Safety.get_report(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Laporan K3 tidak ditemukan.")
         |> redirect(to: ~p"/hr/k3")}

      report ->
        access = Safety.access(user, report)

        if access.summary do
          Safety.refresh_training_recommendations(report.id)

          {:ok,
           socket
           |> assign(:page_title, "Laporan K3 ##{report.id}")
           |> assign(:access, access)
           |> assign(:employee_options, Hris.Scheduling.employee_options())
           |> assign(:user_options, Safety.user_options())
           |> assign(:catalog_options, Safety.k3_catalog_options())
           |> assign(:department_options, department_options())
           |> assign(:capa_target, nil)
           |> allow_upload(:attachment_files,
             accept: ~w(.jpg .jpeg .png .webp .pdf),
             max_entries: Safety.max_photos(),
             max_file_size: Documents.max_bytes()
           )
           |> allow_upload(:capa_photos,
             accept: ~w(.jpg .jpeg .png .webp .pdf),
             max_entries: Safety.max_photos(),
             max_file_size: Documents.max_bytes()
           )
           |> load_report(report.id)}
        else
          {:ok,
           socket
           |> put_flash(:error, "Anda tidak memiliki akses ke laporan K3 ini.")
           |> redirect(to: ~p"/hr/k3")}
        end
    end
  end

  defp department_options do
    Enum.map(Hris.Employees.list_departments(), &{&1.name, &1.id})
  end

  defp load_report(socket, report_id) do
    user = socket.assigns.current_scope.user
    report = Safety.get_report(report_id)

    socket
    |> assign(:report, report)
    |> assign(:access, Safety.access(user, report))
    |> assign(:today, Attendance.jakarta_today())
  end

  defp reload(socket), do: load_report(socket, socket.assigns.report.id)

  defp handle_result(socket, {:ok, _report}, message) do
    {:noreply, socket |> assign(:capa_target, nil) |> put_flash(:info, message) |> reload()}
  end

  defp handle_result(socket, {:error, reason}, _message) do
    {:noreply, put_flash(socket, :error, error_message(reason))}
  end

  @impl true
  def handle_event("triage", %{"triage" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.triage(user, socket.assigns.report, params),
      "Triase disimpan."
    )
  end

  def handle_event("reject", %{"reject" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.reject_report(user, socket.assigns.report, params),
      "Laporan ditolak beralasan (tidak dihapus)."
    )
  end

  def handle_event("external", %{"external" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.update_external_report(user, socket.assigns.report, params),
      "Penanda pelaporan eksternal disimpan."
    )
  end

  def handle_event("start_investigation", _params, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.start_investigation(user, socket.assigns.report),
      "Investigasi dimulai."
    )
  end

  def handle_event("fast_track", %{"fast_track" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.fast_track(user, socket.assigns.report, params["reason"]),
      "Jalur cepat ke tindakan korektif dicatat."
    )
  end

  def handle_event("save_investigation", %{"investigation" => params} = all, socket) do
    user = socket.assigns.current_scope.user
    complete? = all["complete"] == "true"

    handle_result(
      socket,
      Safety.save_investigation(user, socket.assigns.report, params, complete: complete?),
      if(complete?,
        do: "Investigasi selesai, masuk tindakan korektif.",
        else: "Investigasi disimpan."
      )
    )
  end

  def handle_event("add_victim", %{"victim" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.add_victim(user, socket.assigns.report, params),
      "Korban dicatat (kategori kasar saja)."
    )
  end

  def handle_event("update_victim", %{"victim" => params}, socket) do
    user = socket.assigns.current_scope.user
    victim = Enum.find(socket.assigns.report.victims, &(to_string(&1.id) == params["id"]))

    if victim do
      handle_result(socket, Safety.update_victim(user, victim, params), "Data korban diperbarui.")
    else
      {:noreply, put_flash(socket, :error, "Korban tidak ditemukan.")}
    end
  end

  def handle_event("remove_victim", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    victim = Enum.find(socket.assigns.report.victims, &(to_string(&1.id) == id))

    if victim do
      handle_result(socket, Safety.remove_victim(user, victim), "Baris korban dihapus.")
    else
      {:noreply, put_flash(socket, :error, "Korban tidak ditemukan.")}
    end
  end

  def handle_event("add_person", %{"person" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.add_person(user, socket.assigns.report, params),
      "Pihak terlibat dicatat."
    )
  end

  def handle_event("remove_person", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    person = Enum.find(socket.assigns.report.people, &(to_string(&1.id) == id))

    if person do
      handle_result(socket, Safety.remove_person(user, person), "Pihak terlibat dihapus.")
    else
      {:noreply, put_flash(socket, :error, "Pihak terlibat tidak ditemukan.")}
    end
  end

  def handle_event("add_capa", %{"capa" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.add_capa(user, socket.assigns.report, params),
      "CAPA ditambah dan penanggung jawab dikabari."
    )
  end

  def handle_event("select_capa", %{"id" => id}, socket) do
    capa = Enum.find(socket.assigns.report.corrective_actions, &(to_string(&1.id) == id))
    {:noreply, assign(socket, :capa_target, capa)}
  end

  def handle_event("complete_capa", %{"capa" => params}, socket) do
    user = socket.assigns.current_scope.user

    case socket.assigns.capa_target do
      nil ->
        {:noreply, put_flash(socket, :error, "Pilih CAPA terlebih dahulu.")}

      capa ->
        case consume_files(socket, :capa_photos) do
          {:ok, files, socket} ->
            handle_result(
              socket,
              Safety.complete_capa(user, capa, params["evidence_note"], files),
              "CAPA ditandai selesai, menunggu verifikasi pihak lain."
            )

          {:error, message, socket} ->
            {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  def handle_event("verify_capa", %{"verify" => params}, socket) do
    user = socket.assigns.current_scope.user

    capa =
      Enum.find(socket.assigns.report.corrective_actions, &(to_string(&1.id) == params["id"]))

    if capa do
      handle_result(
        socket,
        Safety.verify_capa(user, capa, params["decision"], params["reason"]),
        "Verifikasi CAPA dicatat."
      )
    else
      {:noreply, put_flash(socket, :error, "CAPA tidak ditemukan.")}
    end
  end

  def handle_event("cancel_capa", %{"cancel" => params}, socket) do
    user = socket.assigns.current_scope.user

    capa =
      Enum.find(socket.assigns.report.corrective_actions, &(to_string(&1.id) == params["id"]))

    if capa do
      handle_result(
        socket,
        Safety.cancel_capa(user, capa, params["reason"]),
        "CAPA dibatalkan beralasan."
      )
    else
      {:noreply, put_flash(socket, :error, "CAPA tidak ditemukan.")}
    end
  end

  def handle_event("no_action", %{"no_action" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.set_no_action(user, socket.assigns.report, params["statement"]),
      "Pernyataan tidak perlu tindakan dicatat."
    )
  end

  def handle_event("close", _params, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.close_report(user, socket.assigns.report),
      "Laporan K3 ditutup, pelapor dikabari ringkas."
    )
  end

  def handle_event("reopen", %{"reopen" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.reopen_report(user, socket.assigns.report, params["reason"]),
      "Laporan dibuka kembali ke tindakan korektif."
    )
  end

  def handle_event("add_attachment", %{"attachment" => params}, socket) do
    user = socket.assigns.current_scope.user

    case consume_files(socket, :attachment_files) do
      {:ok, [], socket} ->
        {:noreply, put_flash(socket, :error, "Pilih berkas lampiran terlebih dahulu.")}

      {:ok, files, socket} ->
        result =
          Enum.reduce_while(files, {:ok, socket.assigns.report}, fn file, {:ok, _report} ->
            case Safety.add_attachment(user, socket.assigns.report, file, params["context"]) do
              {:ok, report} -> {:cont, {:ok, report}}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          end)

        handle_result(socket, result, "Lampiran ditambah.")

      {:error, message, socket} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("training_recommendation", %{"recommendation" => params}, socket) do
    user = socket.assigns.current_scope.user

    handle_result(
      socket,
      Safety.create_training_recommendation(user, socket.assigns.report, params),
      "Usulan pelatihan ulang dibuat (peserta tidak otomatis terdaftar)."
    )
  end

  def handle_event("training_followed_up", %{"follow_up" => params}, socket) do
    user = socket.assigns.current_scope.user

    recommendation =
      Enum.find(
        socket.assigns.report.training_recommendations,
        &(to_string(&1.id) == params["id"])
      )

    if recommendation do
      handle_result(
        socket,
        Safety.mark_training_followed_up(user, recommendation, params["reason"]),
        "Usulan pelatihan ditandai sudah ditindaklanjuti."
      )
    else
      {:noreply, put_flash(socket, :error, "Usulan pelatihan tidak ditemukan.")}
    end
  end

  defp consume_files(socket, upload_name) do
    upload = Map.fetch!(socket.assigns.uploads, upload_name)

    if Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) do
      {:error, "Berkas tidak valid: jpg/png/webp atau PDF, maks 10 MB, maks 5 berkas.", socket}
    else
      files =
        consume_uploaded_entries(socket, upload_name, fn %{path: path}, entry ->
          {:ok,
           %{
             binary: File.read!(path),
             content_type: entry.client_type,
             filename: entry.client_name
           }}
        end)

      {:ok, files, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/k3">
      <.header>
        Laporan K3 #{@report.id}
        <:subtitle>
          {Report.kind_label(@report.kind)} · {@report.area} ·
          kejadian {Safety.format_datetime(@report.occurred_at)}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/k3"} class="btn btn-outline min-h-11">
            <.icon name="hero-arrow-left" class="size-5" /> Daftar
          </.link>
        </:actions>
      </.header>

      <section id="k3-detail-summary" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center gap-2 pb-3">
          <.k3_status_badge status={@report.status} />
          <.k3_kind_badge kind={@report.kind} />
          <.k3_severity_badge severity={@report.severity} />
          <span
            :if={@report.external_report_status == "perlu_belum"}
            class="badge badge-warning whitespace-nowrap"
          >
            Perlu ditindaklanjuti pelaporan eksternal
          </span>
          <span :if={@report.duplicate_of_id} class="badge badge-ghost whitespace-nowrap">
            Duplikat dari #{@report.duplicate_of_id}
          </span>
        </div>
        <dl class="grid gap-2 text-sm sm:grid-cols-2">
          <div>
            <dt class="text-base-content/60">Departemen</dt>
            <dd class="font-medium">{(@report.department && @report.department.name) || "-"}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Dilaporkan</dt>
            <dd class="font-medium">
              {Safety.format_datetime(@report.inserted_at)}
              <span :if={Safety.late_hours(@report) >= 24}>
                (terlambat {Safety.late_hours(@report)} jam, tetap diterima)
              </span>
            </dd>
          </div>
          <div :if={@report.shift_name}>
            <dt class="text-base-content/60">Shift saat kejadian (snapshot pelapor)</dt>
            <dd class="font-medium">{@report.shift_name}</dd>
          </div>
          <div :if={@report.investigation_due_on}>
            <dt class="text-base-content/60">Tenggat investigasi</dt>
            <dd class="font-medium">{Safety.format_date(@report.investigation_due_on)}</dd>
          </div>
          <div :if={@access.reporter_identity}>
            <dt class="text-base-content/60">Pelapor (hanya k3.manage/investigator)</dt>
            <dd class="font-medium break-words">
              {reporter_name(@report)}
            </dd>
          </div>
          <div :if={@access.full and @report.investigator_user}>
            <dt class="text-base-content/60">Investigator</dt>
            <dd class="font-medium break-words">{@report.investigator_user.email}</dd>
          </div>
        </dl>
        <div :if={@access.description} class="pt-3">
          <h3 class="pb-1 text-sm font-semibold text-base-content/60">Uraian laporan</h3>
          <p class="text-sm leading-relaxed whitespace-pre-wrap break-words">
            {@report.description}
          </p>
        </div>
        <p :if={@report.classification_changed_from} class="pt-2 text-sm text-base-content/70">
          Klasifikasi diubah dari {Report.kind_label(@report.classification_changed_from)}: {@report.classification_change_reason}
        </p>
        <p :if={@report.rejection_reason} class="pt-2 text-sm text-base-content/70">
          Alasan ditolak: {@report.rejection_reason}
        </p>
        <p :if={@report.fast_track_reason} class="pt-2 text-sm text-base-content/70">
          Jalur cepat tanpa investigasi: {@report.fast_track_reason}
        </p>
        <p :if={@report.no_action_statement} class="pt-2 text-sm text-base-content/70">
          Tidak perlu tindakan: {@report.no_action_statement}
        </p>
        <p :if={not @access.full} class="alert alert-info mt-3 text-sm">
          Anda melihat ringkasan saja. Rincian korban, foto, nama pelapor, dan
          saksi hanya untuk k3.manage dan investigator.
        </p>
      </section>

      <%!-- Triase / tolak --%>
      <section
        :if={@access.manage and @report.status in ["baru", "triase"]}
        id="k3-triage"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-3 text-lg font-semibold tracking-tight">Triase</h2>
        <.form
          for={
            to_form(
              %{
                "kind" => @report.kind,
                "severity" => @report.severity || "",
                "investigator_user_id" => @report.investigator_user_id || "",
                "external_report_status" => @report.external_report_status,
                "external_reported_on" => @report.external_reported_on,
                "external_note" => @report.external_note || "",
                "classification_change_reason" => ""
              },
              as: :triage
            )
          }
          id="k3-triage-form"
          phx-submit="triage"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input
            name="triage[kind]"
            value={@report.kind}
            type="select"
            label="Jenis final"
            options={for kind <- Report.kinds(), do: {Report.kind_label(kind), kind}}
          />
          <.input
            name="triage[severity]"
            value={@report.severity || ""}
            type="select"
            label="Keparahan"
            prompt="— pilih keparahan —"
            options={
              for severity <- Report.severities(),
                  do: {Report.severity_label(severity), severity}
            }
            required
          />
          <.input
            name="triage[investigator_user_id]"
            value={@report.investigator_user_id || ""}
            type="select"
            label="Investigator"
            prompt="— belum ditunjuk —"
            options={@user_options}
          />
          <.input
            name="triage[external_report_status]"
            value={@report.external_report_status}
            type="select"
            label="Pelaporan eksternal (BPJS/Disnaker)"
            options={
              for status <- Report.external_statuses(),
                  do: {Report.external_label(status), status}
            }
          />
          <.input
            name="triage[external_reported_on]"
            value={@report.external_reported_on}
            type="date"
            label="Tanggal lapor eksternal (bila sudah)"
          />
          <.input
            name="triage[classification_change_reason]"
            value=""
            label="Alasan ubah klasifikasi (wajib bila jenis diubah)"
          />
          <div class="sm:col-span-2">
            <.input
              name="triage[external_note]"
              value={@report.external_note || ""}
              type="textarea"
              label="Catatan pelaporan eksternal HR"
            />
            <p class="pt-1 text-xs text-base-content/60">
              Sistem hanya menandai status; bentuk/tenggat pelaporan eksternal
              urusan HR/ahli K3, tidak ada pengiriman otomatis.
            </p>
          </div>
          <div class="sm:col-span-2">
            <button type="submit" id="k3-triage-submit" class="btn btn-primary min-h-11">
              Simpan Triase
            </button>
          </div>
        </.form>

        <div class="grid gap-3 pt-4 lg:grid-cols-2">
          <.form
            for={to_form(%{"reason" => "", "duplicate_of_id" => ""}, as: :reject)}
            id="k3-reject-form"
            phx-submit="reject"
            class="grid gap-2 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <h3 class="font-semibold">Tolak / Duplikat</h3>
            <.input name="reject[reason]" value="" label="Alasan penolakan" required />
            <.input
              name="reject[duplicate_of_id]"
              value=""
              type="number"
              label="ID laporan utama (bila duplikat)"
            />
            <div>
              <button type="submit" id="k3-reject-submit" class="btn btn-outline min-h-11">
                Tolak Laporan
              </button>
            </div>
          </.form>

          <div class="grid content-start gap-2 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60">
            <h3 class="font-semibold">Lanjut Alur</h3>
            <button
              :if={@report.status == "triase"}
              type="button"
              phx-click="start_investigation"
              id="k3-start-investigation"
              class="btn btn-outline min-h-11"
            >
              Mulai Investigasi
            </button>
            <.form
              :if={@report.status == "triase"}
              for={to_form(%{"reason" => ""}, as: :fast_track)}
              id="k3-fast-track-form"
              phx-submit="fast_track"
              class="grid gap-2"
            >
              <.input
                name="fast_track[reason]"
                value=""
                label="Alasan jalur cepat (ringan/kondisi saja)"
              />
              <div>
                <button type="submit" id="k3-fast-track-submit" class="btn btn-outline min-h-11">
                  Jalur Cepat ke Tindakan Korektif
                </button>
              </div>
            </.form>
          </div>
        </div>
      </section>

      <%!-- Pelaporan eksternal sesudah triase --%>
      <section
        :if={@access.manage and @report.status not in ["baru", "triase", "ditolak"]}
        id="k3-external"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Pelaporan Eksternal</h2>
        <p class="pb-3 text-sm text-base-content/70">
          Status saat ini: {Report.external_label(@report.external_report_status)}.
          Sistem tidak menyatakan tenggat hukum dan tidak mengirim ke BPJS/Disnaker.
        </p>
        <.form
          for={
            to_form(
              %{
                "external_report_status" => @report.external_report_status,
                "external_reported_on" => @report.external_reported_on,
                "external_note" => @report.external_note || ""
              },
              as: :external
            )
          }
          id="k3-external-form"
          phx-submit="external"
          class="grid gap-3 sm:grid-cols-3"
        >
          <.input
            name="external[external_report_status]"
            value={@report.external_report_status}
            type="select"
            label="Status"
            options={
              for status <- Report.external_statuses(),
                  do: {Report.external_label(status), status}
            }
          />
          <.input
            name="external[external_reported_on]"
            value={@report.external_reported_on}
            type="date"
            label="Tanggal dilaporkan"
          />
          <.input
            name="external[external_note]"
            value={@report.external_note || ""}
            label="Catatan HR"
          />
          <div>
            <button type="submit" class="btn btn-outline min-h-11">Simpan Penanda</button>
          </div>
        </.form>
      </section>

      <%!-- Korban & pihak --%>
      <section :if={@access.victims} id="k3-victims" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Korban & Pihak Terlibat</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Kategori kasar saja — diagnosis/rekam medis tidak dicatat di modul ini.
          Rincian ini hanya terlihat k3.manage dan investigator.
        </p>
        <ul class="space-y-3">
          <li
            :for={victim <- @report.victims}
            id={"k3-victim-#{victim.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <span class="font-semibold break-words">{Victim.display_name(victim)}</span>
              <button
                :if={@access.manage}
                type="button"
                phx-click="remove_victim"
                phx-value-id={victim.id}
                class="btn btn-ghost btn-xs min-h-11 text-error"
              >
                Hapus
              </button>
            </div>
            <p class="pt-1 text-sm text-base-content/70 break-words">
              Bagian tubuh: {Victim.body_part_label(victim.body_part)} ·
              tindakan pertama: {Victim.first_action_label(victim.first_action)} ·
              hari kerja hilang: {victim.lost_workdays || "belum diisi HR"} · {Victim.return_label(
                victim.return_status
              )}
              <span :if={victim.external_note}>· {victim.external_note}</span>
            </p>
            <.form
              for={to_form(victim_params(victim), as: :victim)}
              id={"k3-victim-form-#{victim.id}"}
              phx-submit="update_victim"
              class="grid gap-2 pt-3 sm:grid-cols-3"
            >
              <input type="hidden" name="victim[id]" value={victim.id} />
              <input type="hidden" name="victim[employee_id]" value={victim.employee_id} />
              <input type="hidden" name="victim[external_name]" value={victim.external_name} />
              <.input
                name="victim[body_part]"
                value={victim.body_part || ""}
                type="select"
                label="Bagian tubuh (kategori)"
                prompt="—"
                options={for part <- Victim.body_parts(), do: {Victim.body_part_label(part), part}}
              />
              <.input
                name="victim[first_action]"
                value={victim.first_action || ""}
                type="select"
                label="Tindakan pertama"
                prompt="—"
                options={
                  for action <- Victim.first_actions(),
                      do: {Victim.first_action_label(action), action}
                }
              />
              <.input
                name="victim[lost_workdays]"
                value={victim.lost_workdays}
                type="number"
                label="Hari kerja hilang (manual HR)"
              />
              <.input
                name="victim[return_status]"
                value={victim.return_status}
                type="select"
                label="Status kembali bekerja"
                options={
                  for status <- Victim.return_statuses(), do: {Victim.return_label(status), status}
                }
              />
              <.input
                name="victim[external_note]"
                value={victim.external_note || ""}
                label="Keterangan pihak luar"
              />
              <div class="flex items-end">
                <button type="submit" class="btn btn-outline btn-sm min-h-11">Simpan Korban</button>
              </div>
            </.form>
          </li>
        </ul>

        <.form
          :if={Report.open?(@report)}
          for={to_form(%{}, as: :victim)}
          id="k3-add-victim-form"
          phx-submit="add_victim"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-2"
        >
          <h3 class="font-semibold sm:col-span-2">Tambah Korban</h3>
          <.input
            name="victim[employee_id]"
            value=""
            type="select"
            label="Karyawan korban"
            prompt="— pihak luar / isi nama di bawah —"
            options={@employee_options}
          />
          <.input name="victim[external_name]" value="" label="Nama pihak luar (kontraktor/tamu)" />
          <.input
            name="victim[body_part]"
            value=""
            type="select"
            label="Bagian tubuh (kategori kasar)"
            prompt="—"
            options={for part <- Victim.body_parts(), do: {Victim.body_part_label(part), part}}
          />
          <.input
            name="victim[first_action]"
            value=""
            type="select"
            label="Tindakan pertama"
            prompt="—"
            options={
              for action <- Victim.first_actions(), do: {Victim.first_action_label(action), action}
            }
          />
          <div class="sm:col-span-2">
            <button type="submit" id="k3-add-victim-submit" class="btn btn-outline min-h-11">
              Tambah Korban
            </button>
          </div>
        </.form>

        <ul class="space-y-2 pt-4">
          <li
            :for={person <- @report.people}
            id={"k3-person-#{person.id}"}
            class="flex flex-wrap items-center justify-between gap-2 rounded-box bg-base-100 px-4 py-2 text-sm ring-1 ring-base-300/60"
          >
            <span class="break-words">
              <strong>{Person.role_label(person.role)}:</strong> {Person.display_name(person)}
            </span>
            <button
              :if={@access.manage}
              type="button"
              phx-click="remove_person"
              phx-value-id={person.id}
              class="btn btn-ghost btn-xs min-h-11 text-error"
            >
              Hapus
            </button>
          </li>
        </ul>

        <.form
          :if={Report.open?(@report)}
          for={to_form(%{}, as: :person)}
          id="k3-add-person-form"
          phx-submit="add_person"
          class="mt-3 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-3"
        >
          <h3 class="font-semibold sm:col-span-3">Tambah Saksi / Terlibat / Penolong</h3>
          <.input
            name="person[employee_id]"
            value=""
            type="select"
            label="Karyawan"
            prompt="— isi nama di samping —"
            options={@employee_options}
          />
          <.input name="person[name]" value="" label="Nama (bila bukan karyawan)" />
          <.input
            name="person[role]"
            value="saksi"
            type="select"
            label="Peran"
            options={for role <- Person.roles(), do: {Person.role_label(role), role}}
          />
          <div class="sm:col-span-3">
            <button type="submit" id="k3-add-person-submit" class="btn btn-outline min-h-11">
              Tambah Pihak
            </button>
          </div>
        </.form>
      </section>

      <%!-- Investigasi --%>
      <section
        :if={
          @access.full and
            @report.status in ["investigasi", "tindakan_korektif", "verifikasi", "ditutup"]
        }
        id="k3-investigation"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Investigasi & Akar Masalah</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Fokus perbaikan sistem. Kategori "manusia" tidak otomatis berarti
          menyalahkan korban — periksa kompetensi, kelelahan, dan prosedur.
        </p>
        <.form
          for={to_form(investigation_params(@report.investigation), as: :investigation)}
          id="k3-investigation-form"
          phx-submit="save_investigation"
          class="grid gap-3"
        >
          <.input
            name="investigation[chronology]"
            value={investigation_value(@report.investigation, :chronology)}
            type="textarea"
            label="Kronologi / urutan kejadian"
          />
          <fieldset>
            <legend class="label-text pb-1 font-medium">Akar masalah (boleh lebih dari satu)</legend>
            <div class="flex flex-wrap gap-2">
              <label
                :for={cause <- Investigation.root_causes()}
                class="flex min-h-11 cursor-pointer items-center gap-2 rounded-box bg-base-100 px-3 py-2 text-sm ring-1 ring-base-300/60"
              >
                <input
                  type="checkbox"
                  name="investigation[root_causes][]"
                  value={cause}
                  checked={cause in investigation_causes(@report.investigation)}
                  class="checkbox checkbox-sm"
                />
                {Investigation.root_cause_label(cause)}
              </label>
            </div>
          </fieldset>
          <.input
            name="investigation[primary_root_cause]"
            value={investigation_value(@report.investigation, :primary_root_cause)}
            type="select"
            label="Akar masalah utama"
            prompt="— pilih utama —"
            options={
              for cause <- Investigation.root_causes(),
                  do: {Investigation.root_cause_label(cause), cause}
            }
          />
          <.input
            name="investigation[contributing_factors]"
            value={investigation_value(@report.investigation, :contributing_factors)}
            type="textarea"
            label="Faktor penyumbang"
          />
          <.input
            name="investigation[conclusion]"
            value={investigation_value(@report.investigation, :conclusion)}
            type="textarea"
            label="Kesimpulan"
          />
          <.input
            name="investigation[needs_retraining]"
            value={investigation_needs_retraining(@report.investigation)}
            type="checkbox"
            label="Perlu pelatihan ulang (kompetensi terkait)"
          />
          <div
            :if={@report.status in ["investigasi", "tindakan_korektif"]}
            class="flex flex-wrap gap-2"
          >
            <button type="submit" id="k3-investigation-save" class="btn btn-outline min-h-11">
              Simpan Draf Investigasi
            </button>
            <button
              type="submit"
              name="complete"
              value="true"
              id="k3-investigation-complete"
              class="btn btn-primary min-h-11"
            >
              Selesaikan Investigasi
            </button>
          </div>
        </.form>
      </section>

      <%!-- CAPA --%>
      <section id="k3-capa" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Tindakan Korektif (CAPA)</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {length(@report.corrective_actions)} CAPA
          </span>
        </div>
        <div
          :if={@report.corrective_actions == []}
          class="rounded-box bg-base-100 px-4 py-6 text-center ring-1 ring-dashed ring-base-300"
        >
          <p class="text-sm text-base-content/70">
            Belum ada CAPA. Laporan tidak bisa ditutup tanpa CAPA terverifikasi
            atau pernyataan tidak perlu tindakan.
          </p>
        </div>
        <ul class="space-y-3">
          <li
            :for={capa <- @report.corrective_actions}
            id={"k3-capa-#{capa.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
              <span class="min-w-0 font-semibold break-words">{capa.description}</span>
              <.capa_status_badge status={capa.status} />
            </div>
            <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
              {CorrectiveAction.kind_label(capa.kind)} ·
              penanggung jawab {CorrectiveAction.assignee_name(capa)} ·
              tenggat {Safety.format_date(capa.due_on)}
              <span :if={CorrectiveAction.overdue?(capa, @today)} class="font-semibold text-error">
                · lewat tenggat
              </span>
            </p>
            <p :if={capa.evidence_note} class="pt-1 text-sm break-words">
              Bukti: {capa.evidence_note}
            </p>
            <p :if={capa.verification_rejection_reason} class="pt-1 text-sm text-error break-words">
              Verifikasi ditolak: {capa.verification_rejection_reason}
            </p>
            <p :if={capa.cancellation_reason} class="pt-1 text-sm text-base-content/70 break-words">
              Dibatalkan: {capa.cancellation_reason}
            </p>
            <ul :if={@access.photos and capa.attachments != []} class="space-y-1 pt-2 text-sm">
              <li :for={attachment <- capa.attachments}>
                <a
                  href={~p"/k3/lampiran/#{attachment.id}"}
                  target="_blank"
                  rel="noopener"
                  class="link link-primary break-words"
                >
                  Bukti foto: {attachment.original_filename || "lampiran"}
                </a>
              </li>
            </ul>

            <div class="flex flex-wrap gap-2 pt-3">
              <button
                :if={capa.status == "terbuka" and (@access.manage or @access.investigator)}
                type="button"
                phx-click="select_capa"
                phx-value-id={capa.id}
                id={"k3-complete-capa-#{capa.id}"}
                class="btn btn-outline btn-sm min-h-11"
              >
                Tandai Selesai + Bukti
              </button>
            </div>

            <.form
              :if={
                capa.status == "selesai_menunggu_verifikasi" and
                  (@access.manage or @access.investigator)
              }
              for={to_form(%{"id" => capa.id, "decision" => "terima", "reason" => ""}, as: :verify)}
              id={"k3-verify-capa-#{capa.id}"}
              phx-submit="verify_capa"
              class="mt-3 grid gap-2 rounded-box bg-base-200/60 p-3 sm:grid-cols-[auto_1fr_auto]"
            >
              <input type="hidden" name="verify[id]" value={capa.id} />
              <.input
                name="verify[decision]"
                value="terima"
                type="select"
                label="Verifikasi (bukan pelaksana)"
                options={[{"Terima", "terima"}, {"Tolak", "tolak"}]}
              />
              <.input name="verify[reason]" value="" label="Alasan (wajib bila tolak)" />
              <div class="flex items-end">
                <button type="submit" class="btn btn-primary btn-sm min-h-11">Verifikasi</button>
              </div>
            </.form>

            <.form
              :if={@access.manage and capa.status in ["terbuka", "selesai_menunggu_verifikasi"]}
              for={to_form(%{"id" => capa.id, "reason" => ""}, as: :cancel)}
              id={"k3-cancel-capa-#{capa.id}"}
              phx-submit="cancel_capa"
              class="mt-2 grid gap-2 sm:grid-cols-[1fr_auto]"
            >
              <input type="hidden" name="cancel[id]" value={capa.id} />
              <.input name="cancel[reason]" value="" label="Alasan batalkan CAPA" />
              <div class="flex items-end">
                <button type="submit" class="btn btn-outline btn-sm min-h-11 text-error">
                  Batalkan CAPA
                </button>
              </div>
            </.form>
          </li>
        </ul>

        <.form
          :if={@capa_target}
          for={to_form(%{"evidence_note" => ""}, as: :capa)}
          id="k3-capa-complete-form"
          phx-submit="complete_capa"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
        >
          <h3 class="font-semibold break-words">Selesaikan: {@capa_target.description}</h3>
          <.input
            name="capa[evidence_note]"
            value=""
            type="textarea"
            label="Catatan bukti selesai"
          />
          <div>
            <label class="label" for={@uploads.capa_photos.ref}>
              <span class="label-text font-medium">Foto bukti (maks 5)</span>
            </label>
            <.live_file_input upload={@uploads.capa_photos} class="file-input min-h-11 w-full" />
          </div>
          <div>
            <button type="submit" id="k3-capa-complete-submit" class="btn btn-primary min-h-11">
              Kirim Bukti — Menunggu Verifikasi
            </button>
          </div>
        </.form>

        <.form
          :if={
            (@access.manage or @access.investigator) and
              @report.status in ["investigasi", "tindakan_korektif", "verifikasi"]
          }
          for={to_form(%{}, as: :capa)}
          id="k3-add-capa-form"
          phx-submit="add_capa"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-2"
        >
          <h3 class="font-semibold sm:col-span-2">Tambah CAPA</h3>
          <div class="sm:col-span-2">
            <.input
              name="capa[description]"
              value=""
              type="textarea"
              label="Uraian tindakan"
              required
            />
          </div>
          <.input
            name="capa[kind]"
            value="korektif"
            type="select"
            label="Jenis"
            options={
              for kind <- CorrectiveAction.kinds(),
                  do: {CorrectiveAction.kind_label(kind), kind}
            }
          />
          <.input name="capa[due_on]" value="" type="date" label="Tenggat" required />
          <.input
            name="capa[assignee_employee_id]"
            value=""
            type="select"
            label="Penanggung jawab (karyawan)"
            prompt="— label bebas di samping —"
            options={@employee_options}
          />
          <.input
            name="capa[assignee_label]"
            value=""
            label="Label penanggung jawab (mis. Maintenance)"
          />
          <div class="sm:col-span-2">
            <button type="submit" id="k3-add-capa-submit" class="btn btn-outline min-h-11">
              Tambah CAPA
            </button>
          </div>
        </.form>

        <.form
          :if={@access.manage and @report.status in ["tindakan_korektif", "verifikasi"]}
          for={to_form(%{"statement" => ""}, as: :no_action)}
          id="k3-no-action-form"
          phx-submit="no_action"
          class="mt-3 grid gap-2 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-[1fr_auto]"
        >
          <.input
            name="no_action[statement]"
            value=""
            label="Pernyataan tidak perlu tindakan (beralasan, pengganti CAPA)"
          />
          <div class="flex items-end">
            <button type="submit" class="btn btn-outline min-h-11">Catat Pernyataan</button>
          </div>
        </.form>
      </section>

      <%!-- Lampiran --%>
      <section :if={@access.photos} id="k3-attachments" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Foto & Lampiran</h2>
        <p class="pb-3 text-sm text-base-content/70">
          Hanya k3.manage dan investigator; akses tercatat audit. Thumbnail
          tidak tampil di daftar/panel.
        </p>
        <ul class="space-y-2 text-sm">
          <li
            :for={attachment <- @report.attachments}
            id={"k3-attachment-#{attachment.id}"}
            class="flex flex-wrap items-center justify-between gap-2 rounded-box bg-base-100 px-4 py-2 ring-1 ring-base-300/60"
          >
            <span class="min-w-0 break-words">
              {Hris.Safety.Attachment.context_label(attachment.context)} — {attachment.original_filename ||
                "lampiran"}
            </span>
            <a
              href={~p"/k3/lampiran/#{attachment.id}"}
              target="_blank"
              rel="noopener"
              class="btn btn-outline btn-xs min-h-11"
            >
              Lihat
            </a>
          </li>
        </ul>
        <p :if={@report.attachments == []} class="text-sm text-base-content/70">
          Belum ada lampiran.
        </p>

        <.form
          :if={Report.open?(@report)}
          for={to_form(%{"context" => "investigasi"}, as: :attachment)}
          id="k3-add-attachment-form"
          phx-submit="add_attachment"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-2"
        >
          <.input
            name="attachment[context]"
            value="investigasi"
            type="select"
            label="Konteks lampiran"
            options={[{"Lampiran investigasi", "investigasi"}, {"Foto laporan", "laporan"}]}
          />
          <div>
            <label class="label" for={@uploads.attachment_files.ref}>
              <span class="label-text font-medium">Berkas (maks 5, 10 MB)</span>
            </label>
            <.live_file_input
              upload={@uploads.attachment_files}
              class="file-input min-h-11 w-full"
            />
          </div>
          <div class="sm:col-span-2">
            <button type="submit" class="btn btn-outline min-h-11">Tambah Lampiran</button>
          </div>
        </.form>
      </section>

      <%!-- Usulan pelatihan ulang --%>
      <section
        :if={@access.full}
        id="k3-training-recommendations"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Usulan Pelatihan Ulang K3</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Usulan tidak otomatis mendaftarkan peserta — HR pelatihan
          menindaklanjuti lewat sesi pelatihan seperti biasa.
        </p>
        <ul class="space-y-3">
          <li
            :for={rec <- @report.training_recommendations}
            id={"k3-training-rec-#{rec.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <span class="min-w-0 font-semibold break-words">
                {rec.catalog && rec.catalog.title}
              </span>
              <span class="badge badge-ghost whitespace-nowrap">
                {Hris.Safety.TrainingRecommendation.status_label(rec.status)}
              </span>
            </div>
            <p class="pt-1 text-sm text-base-content/70 break-words">
              Sasaran: {(rec.employee && rec.employee.name) ||
                (rec.department && "Departemen #{rec.department.name}") || "-"}
              <span :if={rec.note}>· {rec.note}</span>
              <span :if={rec.follow_up_reason}>· {rec.follow_up_reason}</span>
            </p>
            <.form
              :if={@access.manage and rec.status == "diusulkan"}
              for={to_form(%{"id" => rec.id, "reason" => ""}, as: :follow_up)}
              id={"k3-training-follow-up-#{rec.id}"}
              phx-submit="training_followed_up"
              class="mt-2 grid gap-2 sm:grid-cols-[1fr_auto]"
            >
              <input type="hidden" name="follow_up[id]" value={rec.id} />
              <.input name="follow_up[reason]" value="" label="Alasan tandai manual" />
              <div class="flex items-end">
                <button type="submit" class="btn btn-outline btn-sm min-h-11">
                  Tandai Sudah Ditindaklanjuti
                </button>
              </div>
            </.form>
          </li>
        </ul>

        <.form
          :if={@access.manage and @report.status != "ditolak"}
          for={to_form(%{}, as: :recommendation)}
          id="k3-training-rec-form"
          phx-submit="training_recommendation"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60 sm:grid-cols-2"
        >
          <h3 class="font-semibold sm:col-span-2">Buat Usulan Pelatihan Ulang</h3>
          <.input
            name="recommendation[catalog_id]"
            value=""
            type="select"
            label="Katalog Keselamatan & K3"
            prompt="— pilih katalog —"
            options={@catalog_options}
            required
          />
          <.input
            name="recommendation[employee_id]"
            value=""
            type="select"
            label="Karyawan sasaran"
            prompt="— departemen di bawah —"
            options={@employee_options}
          />
          <.input
            name="recommendation[department_id]"
            value=""
            type="select"
            label="Departemen sasaran"
            prompt="—"
            options={@department_options}
          />
          <.input name="recommendation[note]" value="" label="Catatan usulan" />
          <div class="sm:col-span-2">
            <button type="submit" id="k3-training-rec-submit" class="btn btn-outline min-h-11">
              Buat Usulan
            </button>
            <p :if={@catalog_options == []} class="pt-2 text-xs text-base-content/60">
              Belum ada katalog pelatihan kategori Keselamatan & K3 aktif.
            </p>
          </div>
        </.form>
      </section>

      <%!-- Tutup / buka kembali --%>
      <section
        :if={@access.manage and @report.status in ["verifikasi", "ditutup"]}
        id="k3-close"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-3 text-lg font-semibold tracking-tight">Penutupan</h2>
        <button
          :if={@report.status == "verifikasi"}
          type="button"
          phx-click="close"
          id="k3-close-submit"
          class="btn btn-primary min-h-11"
        >
          Tutup Laporan
        </button>
        <.form
          :if={@report.status == "ditutup"}
          for={to_form(%{"reason" => ""}, as: :reopen)}
          id="k3-reopen-form"
          phx-submit="reopen"
          class="grid gap-2 sm:grid-cols-[1fr_auto]"
        >
          <.input name="reopen[reason]" value="" label="Alasan membuka kembali" required />
          <div class="flex items-end">
            <button type="submit" class="btn btn-outline min-h-11">Buka Kembali</button>
          </div>
        </.form>
      </section>

      <%!-- Riwayat --%>
      <section :if={@access.full} id="k3-history" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-3 text-lg font-semibold tracking-tight">Riwayat</h2>
        <ul class="space-y-2 text-sm">
          <li
            :for={entry <- @report.history}
            class="rounded-box bg-base-100 px-4 py-2 ring-1 ring-base-300/60"
          >
            <span class="font-medium">{entry.action}</span>
            <span class="text-base-content/60">
              · {Safety.format_datetime(entry.inserted_at)}
              <span :if={entry.actor_user}>· {entry.actor_user.email}</span>
              <span :if={entry.from_status || entry.to_status}>
                · {entry.from_status || "-"} → {entry.to_status || "-"}
              </span>
            </span>
            <span :if={entry.reason} class="block break-words">Alasan: {entry.reason}</span>
            <span :if={entry.detail} class="block break-words text-base-content/70">
              {entry.detail}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp reporter_name(report) do
    cond do
      report.reporter_employee -> report.reporter_employee.name
      report.field_reporter_name -> report.field_reporter_name <> " (pelapor lapangan)"
      report.reporter_user -> report.reporter_user.email
      true -> "-"
    end
  end

  defp victim_params(victim) do
    %{
      "id" => victim.id,
      "employee_id" => victim.employee_id,
      "external_name" => victim.external_name || "",
      "external_note" => victim.external_note || "",
      "body_part" => victim.body_part || "",
      "first_action" => victim.first_action || "",
      "lost_workdays" => victim.lost_workdays,
      "return_status" => victim.return_status
    }
  end

  defp investigation_params(nil), do: %{}

  defp investigation_params(investigation) do
    %{
      "chronology" => investigation.chronology || "",
      "root_causes" => investigation.root_causes,
      "primary_root_cause" => investigation.primary_root_cause || "",
      "contributing_factors" => investigation.contributing_factors || "",
      "conclusion" => investigation.conclusion || "",
      "needs_retraining" => investigation.needs_retraining
    }
  end

  defp investigation_value(nil, _field), do: ""
  defp investigation_value(investigation, field), do: Map.get(investigation, field) || ""

  defp investigation_causes(nil), do: []
  defp investigation_causes(investigation), do: investigation.root_causes || []

  defp investigation_needs_retraining(nil), do: false
  defp investigation_needs_retraining(investigation), do: investigation.needs_retraining
end
