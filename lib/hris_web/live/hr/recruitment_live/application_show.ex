defmodule HrisWeb.Hr.RecruitmentLive.ApplicationShow do
  @moduledoc """
  Detail lamaran HR (FR-12 Sprint 14): identitas, CV, riwayat
  tahap, interview + catatan, skor tes, offer (nominal hanya
  manage), konversi jadi karyawan, hapus pelamar retensi.
  """
  use HrisWeb, :live_view

  alias Hris.Employees
  alias Hris.Recruitment
  alias Hris.Recruitment.{Interview, JobOffer}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.get_application(id, user) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Lamaran tidak ditemukan.")
         |> redirect(to: ~p"/hr/rekrutmen")}

      application ->
        {:ok,
         socket
         |> assign(:page_title, "Lamaran #{application.applicant.name}")
         |> assign(:application, application)
         |> assign(:can_manage, Recruitment.can_manage?(user))
         |> assign(:departments, Employees.list_departments())
         |> assign(:positions, Employees.list_positions())
         |> assign(:supervisors, Employees.supervisor_options())
         |> assign(:interviewers, Recruitment.interviewer_options())
         |> assign_forms(application)}
    end
  end

  defp assign_forms(socket, application) do
    offer = Enum.find(application.offers, &(&1.status == "diajukan"))

    socket
    |> assign(:stage_form, to_form(%{"note" => ""}, as: :stage))
    |> assign(
      :reject_form,
      to_form(%{"category" => "tidak_memenuhi_kualifikasi", "note" => ""}, as: :reject)
    )
    |> assign(:revive_form, to_form(%{"note" => ""}, as: :revive))
    |> assign(
      :interview_form,
      to_form(%{"interviewer_id" => "", "scheduled_at" => "", "place" => ""}, as: :interview)
    )
    |> assign(
      :test_form,
      to_form(%{"kind" => "tertulis", "score" => "", "result_note" => ""}, as: :test)
    )
    |> assign(
      :offer_form,
      to_form(
        %{
          "department_id" => application.job_opening.department_id,
          "position_id" => application.job_opening.position_id,
          "employment_status" => application.job_opening.employment_status,
          "supervisor_id" => "",
          "start_on" => "",
          "valid_until" => "",
          "offered_salary" => "",
          "note" => ""
        },
        as: :offer
      )
    )
    |> assign(
      :convert_form,
      to_form(
        %{
          "employee_code" => "",
          "hire_date" => offer && offer.start_on && Date.to_iso8601(offer.start_on),
          "status" =>
            (offer && offer.employment_status) || application.job_opening.employment_status,
          "department_id" =>
            (offer && offer.department_id) || application.job_opening.department_id,
          "position_id" => (offer && offer.position_id) || application.job_opening.position_id,
          "supervisor_id" => offer && offer.supervisor_id,
          # Sprint 17: onboarding otomatis tercentang default,
          # bisa dimatikan HR untuk kasus khusus (OI-40).
          "start_onboarding" => "true"
        },
        as: :convert
      )
    )
    |> assign(:delete_form, to_form(%{"reason" => ""}, as: :delete_applicant))
    |> assign(:note_forms, %{})
    |> assign(:reschedule_forms, %{})
  end

  defp reload(socket) do
    user = socket.assigns.current_scope.user
    application = Recruitment.get_application(socket.assigns.application.id, user)

    socket
    |> assign(:application, application)
    |> assign_forms(application)
  end

  ## Aksi tahap

  @impl true
  def handle_event("move_stage", %{"to" => to_stage} = params, socket) do
    user = socket.assigns.current_scope.user
    note = get_in(params, ["stage", "note"])

    case Recruitment.move_stage(user, socket.assigns.application, to_stage, note) do
      {:ok, _application} ->
        {:noreply,
         socket
         |> put_flash(:info, "Lamaran pindah ke tahap #{Recruitment.stage_label(to_stage)}.")
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("reject", %{"reject" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.reject_application(
           user,
           socket.assigns.application,
           params["category"],
           params["note"]
         ) do
      {:ok, _application} ->
        {:noreply, socket |> put_flash(:info, "Lamaran ditolak dan tercatat.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("revive", %{"revive" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.revive_application(user, socket.assigns.application, params["note"]) do
      {:ok, _application} ->
        {:noreply, socket |> put_flash(:info, "Lamaran dihidupkan kembali.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  ## Interview

  def handle_event("schedule_interview", %{"interview" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.schedule_interview(user, socket.assigns.application, params) do
      {:ok, _interview} ->
        {:noreply, socket |> put_flash(:info, "Interview dijadwalkan.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("reschedule_interview", %{"_id" => id, "reschedule" => params}, socket) do
    user = socket.assigns.current_scope.user

    with %Interview{} = interview <- Recruitment.get_interview(id),
         true <- interview.application_id == socket.assigns.application.id,
         {:ok, _updated} <- Recruitment.reschedule_interview(user, interview, params) do
      {:noreply, socket |> put_flash(:info, "Jadwal interview diubah.") |> reload()}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Interview tidak ditemukan atau tidak bisa diubah.")}
    end
  end

  def handle_event("cancel_interview", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with %Interview{} = interview <- Recruitment.get_interview(id),
         true <- interview.application_id == socket.assigns.application.id,
         {:ok, _updated} <- Recruitment.cancel_interview(user, interview) do
      {:noreply, socket |> put_flash(:info, "Interview dibatalkan.") |> reload()}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, "Interview tidak ditemukan atau tidak bisa dibatalkan.")}
    end
  end

  def handle_event("submit_note", %{"_id" => id, "note" => params}, socket) do
    user = socket.assigns.current_scope.user

    with %Interview{} = interview <- Recruitment.get_interview(id),
         true <- interview.application_id == socket.assigns.application.id,
         {:ok, _updated} <- Recruitment.submit_interview_note(user, interview, params) do
      {:noreply, socket |> put_flash(:info, "Catatan interview tersimpan.") |> reload()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
      _ -> {:noreply, put_flash(socket, :error, "Interview tidak ditemukan.")}
    end
  end

  ## Tes & offer

  def handle_event("record_test", %{"test" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.record_test(user, socket.assigns.application, params) do
      {:ok, _test} ->
        {:noreply, socket |> put_flash(:info, "Hasil tes tercatat.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("create_offer", %{"offer" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.create_offer(user, socket.assigns.application, params) do
      {:ok, _offer} ->
        {:noreply, socket |> put_flash(:info, "Offer dibuat.") |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("decide_offer", %{"id" => id, "decision" => decision}, socket) do
    user = socket.assigns.current_scope.user
    offer = Enum.find(socket.assigns.application.offers, &(to_string(&1.id) == id))

    if offer do
      case Recruitment.decide_offer(user, offer, decision) do
        {:ok, _application} ->
          {:noreply,
           socket
           |> put_flash(:info, "Offer ditandai #{JobOffer.status_label(decision)}.")
           |> reload()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, error_message(reason))}
      end
    else
      {:noreply, put_flash(socket, :error, "Offer tidak ditemukan.")}
    end
  end

  ## Konversi & hapus pelamar

  def handle_event("convert", %{"convert" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Recruitment.convert_to_employee(user, socket.assigns.application, params) do
      {:ok, %{employee: employee} = result} ->
        onboarding_note =
          case Map.get(result, :onboarding) do
            nil ->
              "Onboarding tidak dimulai otomatis; mulai manual dari menu Onboarding bila perlu."

            _onboarding ->
              "Onboarding karyawan baru sudah dimulai dari template bawaan."
          end

        {:noreply,
         socket
         |> put_flash(
           :info,
           "Konversi selesai: karyawan #{employee.employee_code}. #{onboarding_note} " <>
             "Akun pengguna dibuat lewat registrasi + persetujuan System Admin, lalu dihubungkan di Setting → Pengguna."
         )
         |> reload()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("delete_applicant", %{"delete_applicant" => params}, socket) do
    user = socket.assigns.current_scope.user
    applicant = Recruitment.get_applicant(socket.assigns.application.applicant_id)

    case applicant && Recruitment.delete_applicant(user, applicant, params["reason"]) do
      {:ok, _deleted} ->
        {:noreply,
         socket
         |> put_flash(:info, "Data pelamar dihapus (tombstone + audit dipertahankan).")
         |> redirect(to: ~p"/hr/rekrutmen/#{socket.assigns.application.job_opening_id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _ ->
        {:noreply, put_flash(socket, :error, "Pelamar tidak ditemukan.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/rekrutmen">
      <.header>
        {@application.applicant.name}
        <:subtitle>
          {@application.job_opening.title} · Tahap {Recruitment.stage_label(@application.stage)} · {Recruitment.source_label(
            @application.source
          )}
        </:subtitle>
        <:actions>
          <.link
            navigate={~p"/hr/rekrutmen/#{@application.job_opening_id}"}
            class="btn btn-ghost min-h-11"
          >
            Kembali ke pipeline
          </.link>
        </:actions>
      </.header>

      <section id="application-detail" class="rounded-box bg-base-200/60 p-4">
        <dl class="grid gap-2 text-sm sm:grid-cols-2">
          <div>
            <dt class="text-base-content/60">Email</dt><dd class="break-all">
              {@application.applicant.email}
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Telepon / WhatsApp</dt><dd>
              {@application.applicant.phone}
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Tanggal lamar</dt>
            <dd>{Hris.Attendance.format_jakarta_datetime(@application.inserted_at)} WIB</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Persetujuan data</dt>
            <dd>
              {if @application.consent_at,
                do:
                  "#{Hris.Attendance.format_jakarta_datetime(@application.consent_at)} WIB (#{@application.consent_source}, teks #{@application.consent_text_version})",
                else: "-"}
            </dd>
          </div>
          <div :if={@application.cover_note} class="sm:col-span-2">
            <dt class="text-base-content/60">Surat lamaran</dt>
            <dd class="whitespace-pre-line">{@application.cover_note}</dd>
          </div>
          <div :if={@application.stage == "ditolak"} class="sm:col-span-2">
            <dt class="text-base-content/60">Alasan tolak (internal)</dt>
            <dd>
              {Recruitment.rejection_category_label(@application.rejection_category)}
              <span :if={@application.rejection_note}>— {@application.rejection_note}</span>
            </dd>
          </div>
          <div :if={@application.converted_employee} class="sm:col-span-2">
            <dt class="text-base-content/60">Sudah dikonversi</dt>
            <dd>
              <.link
                navigate={~p"/hr/karyawan/#{@application.converted_employee.id}"}
                class="hover:underline"
              >
                {@application.converted_employee.name} ({@application.converted_employee.employee_code})
              </.link>
            </dd>
          </div>
        </dl>

        <div :if={@application.cv_storage_key} class="flex flex-wrap gap-2 pt-4">
          <a
            id="application-cv-view"
            href={~p"/hr/rekrutmen/lamaran/#{@application.id}/cv"}
            target="_blank"
            rel="noopener"
            class="btn btn-primary btn-soft min-h-11"
          >
            Lihat CV
          </a>
          <a
            id="application-cv-download"
            href={~p"/hr/rekrutmen/lamaran/#{@application.id}/cv?unduh=1"}
            class="btn btn-ghost min-h-11"
            download
          >
            Unduh CV
          </a>
          <span class="self-center text-xs text-base-content/60">
            {@application.cv_original_filename}
          </span>
        </div>
        <p :if={is_nil(@application.cv_storage_key)} class="pt-3 text-sm text-base-content/60">
          Tidak ada CV terlampir.
        </p>
      </section>

      <section :if={@can_manage} id="application-actions" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Aksi Tahap</h2>
        <div class="flex flex-wrap gap-2 pt-3">
          <button
            :if={next_stage(@application)}
            type="button"
            id="application-move-next"
            phx-click="move_stage"
            phx-value-to={next_stage(@application)}
            class="btn btn-primary min-h-11"
          >
            Maju ke {Recruitment.stage_label(next_stage(@application))}
          </button>
        </div>
        <.form
          :if={previous_stage(@application)}
          for={@stage_form}
          id="application-move-back-form"
          phx-submit="move_stage"
          class="mt-3 flex flex-wrap items-end gap-2"
        >
          <input type="hidden" name="to" value={previous_stage(@application)} />
          <.input field={@stage_form[:note]} type="text" label="Alasan kembali tahap" required />
          <button type="submit" id="application-move-back" class="btn btn-warning btn-soft min-h-11">
            Kembali ke {Recruitment.stage_label(previous_stage(@application))}
          </button>
        </.form>

        <.form
          :if={@application.stage != "ditolak" and is_nil(@application.converted_employee_id)}
          for={@reject_form}
          id="application-reject-form"
          phx-submit="reject"
          class="mt-4 grid gap-3 sm:grid-cols-3"
        >
          <.input
            field={@reject_form[:category]}
            type="select"
            label="Kategori alasan tolak"
            options={
              Enum.map(
                Recruitment.rejection_categories(),
                &{Recruitment.rejection_category_label(&1), &1}
              )
            }
          />
          <.input field={@reject_form[:note]} type="text" label="Catatan (wajib bila Lainnya)" />
          <div class="self-end">
            <button
              type="submit"
              id="application-reject"
              data-confirm="Tolak lamaran ini?"
              class="btn btn-error btn-soft min-h-11"
            >
              Tolak Lamaran
            </button>
          </div>
        </.form>

        <.form
          :if={@application.stage == "ditolak"}
          for={@revive_form}
          id="application-revive-form"
          phx-submit="revive"
          class="mt-4 flex flex-wrap items-end gap-2"
        >
          <.input field={@revive_form[:note]} type="text" label="Alasan hidupkan kembali" required />
          <button type="submit" id="application-revive" class="btn btn-success btn-soft min-h-11">
            Hidupkan Kembali
          </button>
        </.form>
      </section>

      <section id="application-interviews" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Interview</h2>
        <p :if={@application.interviews == []} class="pt-2 text-sm text-base-content/60">
          Belum ada interview tercatat.
        </p>
        <div class="space-y-3 pt-3">
          <article
            :for={interview <- Enum.sort_by(@application.interviews, & &1.scheduled_at, DateTime)}
            id={"interview-#{interview.id}"}
            class="rounded-box bg-base-100 p-3 ring-1 ring-base-300/60"
          >
            <p class="flex flex-wrap items-center gap-2 text-sm">
              <span class="font-medium">{interview.interviewer && interview.interviewer.email}</span>
              <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                {Interview.status_label(interview.status)}
              </span>
              <span>{Hris.Attendance.format_jakarta_datetime(interview.scheduled_at)} WIB</span>
              <span :if={interview.place}>· {interview.place}</span>
              <span
                :if={
                  interview.status == "terjadwal" and is_nil(interview.submitted_at) and
                    DateTime.compare(interview.scheduled_at, Hris.Attendance.utc_now()) == :lt
                }
                class="badge badge-warning h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
              >
                Lewat jadwal, belum ada catatan
              </span>
            </p>
            <div :if={interview.submitted_at} class="pt-2 text-sm">
              <p class="font-medium">
                Rekomendasi: {Interview.recommendation_label(interview.recommendation)}
              </p>
              <p class="whitespace-pre-line pt-1">{interview.note}</p>
            </div>

            <div
              :if={@can_manage and interview.status == "terjadwal"}
              class="flex flex-wrap gap-2 pt-3"
            >
              <.form
                :let={_f}
                for={%{}}
                as={:reschedule}
                id={"interview-reschedule-form-#{interview.id}"}
                phx-submit="reschedule_interview"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="_id" value={interview.id} />
                <div>
                  <label class="label"><span>Jadwal baru (WIB)</span></label>
                  <input type="datetime-local" name="reschedule[scheduled_at]" required class="input" />
                </div>
                <div>
                  <label class="label"><span>Tempat/media</span></label>
                  <input type="text" name="reschedule[place]" value={interview.place} class="input" />
                </div>
                <button type="submit" class="btn btn-ghost min-h-11">Ubah Jadwal</button>
              </.form>
              <button
                type="button"
                phx-click="cancel_interview"
                phx-value-id={interview.id}
                data-confirm="Batalkan interview ini?"
                class="btn btn-error btn-ghost min-h-11"
              >
                Batalkan
              </button>
            </div>

            <.form
              :let={_f}
              :if={
                is_nil(interview.submitted_at) and interview.status != "batal" and
                  (@can_manage or @current_scope.user.id == interview.interviewer_id)
              }
              for={%{}}
              as={:note}
              id={"interview-note-form-#{interview.id}"}
              phx-submit="submit_note"
              class="mt-3 grid gap-3 sm:grid-cols-2"
            >
              <input type="hidden" name="_id" value={interview.id} />
              <div>
                <label class="label"><span>Rekomendasi</span></label>
                <select name="note[recommendation]" required class="select w-full">
                  <option :for={rec <- Interview.recommendations()} value={rec}>
                    {Interview.recommendation_label(rec)}
                  </option>
                </select>
              </div>
              <div>
                <label class="label"><span>Catatan hasil</span></label>
                <textarea name="note[note]" required rows="3" class="textarea w-full"></textarea>
              </div>
              <div class="sm:col-span-2">
                <button type="submit" class="btn btn-primary btn-soft min-h-11">
                  Simpan Catatan
                </button>
              </div>
            </.form>
          </article>
        </div>

        <.form
          :if={@can_manage}
          for={@interview_form}
          id="interview-schedule-form"
          phx-submit="schedule_interview"
          class="mt-4 grid gap-3 sm:grid-cols-3"
        >
          <.input
            field={@interview_form[:interviewer_id]}
            type="select"
            label="Interviewer"
            prompt="— pilih pengguna aktif —"
            options={@interviewers}
            required
          />
          <.input
            field={@interview_form[:scheduled_at]}
            type="datetime-local"
            label="Jadwal (WIB)"
            required
          />
          <.input field={@interview_form[:place]} type="text" label="Tempat / media" />
          <div class="sm:col-span-3">
            <button type="submit" id="interview-schedule-submit" class="btn btn-primary min-h-11">
              Jadwalkan Interview
            </button>
          </div>
        </.form>
      </section>

      <section id="application-tests" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Tes</h2>
        <p class="pt-1 text-xs text-base-content/60">
          Skor bukan penentu otomatis; pindah ke Offer tetap keputusan HR.
        </p>
        <ul class="space-y-2 pt-3 text-sm">
          <li
            :for={test <- Enum.sort_by(@application.tests, & &1.id)}
            id={"application-test-#{test.id}"}
          >
            <span class="font-medium">{test.kind}</span>
            <span :if={test.score}>— skor {test.score}</span>
            <span :if={test.result_note}>— {test.result_note}</span>
          </li>
        </ul>
        <.form
          :if={@can_manage and @application.stage == "tes"}
          for={@test_form}
          id="application-test-form"
          phx-submit="record_test"
          class="mt-4 grid gap-3 sm:grid-cols-3"
        >
          <.input field={@test_form[:kind]} type="text" label="Jenis tes" required />
          <.input field={@test_form[:score]} type="number" label="Skor (0-100)" min="0" max="100" />
          <.input field={@test_form[:result_note]} type="text" label="Catatan hasil" />
          <div class="sm:col-span-3">
            <button type="submit" id="application-test-submit" class="btn btn-primary min-h-11">
              Catat Hasil Tes
            </button>
          </div>
        </.form>
      </section>

      <section id="application-offers" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Offer</h2>
        <div class="space-y-3 pt-3">
          <article
            :for={offer <- Enum.sort_by(@application.offers, & &1.id, :desc)}
            id={"job-offer-#{offer.id}"}
            class="rounded-box bg-base-100 p-3 text-sm ring-1 ring-base-300/60"
          >
            <p class="flex flex-wrap items-center gap-2">
              <span class="badge badge-outline h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium">
                {JobOffer.status_label(
                  Recruitment.offer_display_status(offer, Hris.Attendance.jakarta_today())
                )}
              </span>
              <span>
                {[
                  offer.department && offer.department.name,
                  offer.position && offer.position.name,
                  Hris.Employees.Employee.status_label(offer.employment_status)
                ]
                |> Enum.reject(&is_nil/1)
                |> Enum.join(" · ")}
              </span>
            </p>
            <dl class="grid gap-1 pt-2 sm:grid-cols-2">
              <div>
                <dt class="text-base-content/60">Atasan langsung</dt><dd>
                  {(offer.supervisor && offer.supervisor.name) || "Tanpa atasan"}
                </dd>
              </div>
              <div>
                <dt class="text-base-content/60">Tanggal mulai</dt><dd>{offer.start_on || "-"}</dd>
              </div>
              <div>
                <dt class="text-base-content/60">Berlaku sampai</dt><dd>
                  {offer.valid_until || "-"}
                </dd>
              </div>
              <div :if={@can_manage}>
                <dt class="text-base-content/60">Nominal gaji ditawarkan</dt>
                <dd id={"job-offer-salary-#{offer.id}"}>
                  {if offer.offered_salary,
                    do: "Rp #{format_rupiah(offer.offered_salary)}",
                    else: "Tanpa nominal tercatat"}
                </dd>
              </div>
            </dl>
            <p :if={offer.note} class="whitespace-pre-line pt-2">{offer.note}</p>
            <div :if={@can_manage and offer.status == "diajukan"} class="flex flex-wrap gap-2 pt-3">
              <button
                type="button"
                id={"job-offer-accept-#{offer.id}"}
                phx-click="decide_offer"
                phx-value-id={offer.id}
                phx-value-decision="diterima"
                class="btn btn-success btn-soft min-h-11"
              >
                Offer Diterima Pelamar
              </button>
              <button
                type="button"
                phx-click="decide_offer"
                phx-value-id={offer.id}
                phx-value-decision="ditolak"
                data-confirm="Tandai offer ditolak pelamar?"
                class="btn btn-error btn-ghost min-h-11"
              >
                Offer Ditolak
              </button>
            </div>
          </article>
        </div>

        <.form
          :if={@can_manage and @application.stage == "offer"}
          for={@offer_form}
          id="job-offer-form"
          phx-submit="create_offer"
          class="mt-4 grid gap-3 sm:grid-cols-2"
        >
          <.input
            field={@offer_form[:department_id]}
            type="select"
            label="Departemen"
            prompt="— tanpa departemen —"
            options={Enum.map(@departments, &{&1.name, &1.id})}
          />
          <.input
            field={@offer_form[:position_id]}
            type="select"
            label="Jabatan"
            prompt="— tanpa jabatan —"
            options={Enum.map(@positions, &{&1.name, &1.id})}
          />
          <.input
            field={@offer_form[:employment_status]}
            type="select"
            label="Status karyawan"
            options={[{"Tetap", "tetap"}, {"Kontrak", "kontrak"}, {"Harian", "harian"}]}
          />
          <.input
            field={@offer_form[:supervisor_id]}
            type="select"
            label="Atasan langsung"
            prompt="— tanpa atasan —"
            options={@supervisors}
          />
          <.input field={@offer_form[:start_on]} type="date" label="Tanggal mulai ditawarkan" />
          <.input field={@offer_form[:valid_until]} type="date" label="Offer berlaku sampai" />
          <.input
            field={@offer_form[:offered_salary]}
            type="number"
            label="Nominal gaji pokok ditawarkan (Rp, hanya recruitment.manage)"
            min="1"
          />
          <.input field={@offer_form[:note]} type="textarea" label="Catatan offer" rows="3" />
          <div class="sm:col-span-2">
            <button type="submit" id="job-offer-submit" class="btn btn-primary min-h-11">
              Buat Offer
            </button>
          </div>
        </.form>
      </section>

      <section
        :if={
          @can_manage and @application.stage == "diterima" and
            is_nil(@application.converted_employee_id)
        }
        id="application-convert"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Konversi Jadi Karyawan</h2>
        <p class="pt-1 text-sm text-base-content/70">
          Satu transaksi: data karyawan + CV menjadi dokumen karyawan +
          onboarding dari template bawaan (bisa dimatikan di bawah).
          Nominal offer tidak otomatis menjadi konfigurasi gaji payroll;
          akun pengguna dibuat lewat registrasi + persetujuan System Admin.
        </p>
        <.form
          for={@convert_form}
          id="application-convert-form"
          phx-submit="convert"
          class="mt-3 grid gap-3 sm:grid-cols-2"
        >
          <.input field={@convert_form[:employee_code]} type="text" label="Kode karyawan" required />
          <.input field={@convert_form[:hire_date]} type="date" label="Tanggal masuk" required />
          <.input
            field={@convert_form[:status]}
            type="select"
            label="Status karyawan"
            options={[{"Tetap", "tetap"}, {"Kontrak", "kontrak"}, {"Harian", "harian"}]}
          />
          <.input
            field={@convert_form[:department_id]}
            type="select"
            label="Departemen"
            prompt="— tanpa departemen —"
            options={Enum.map(@departments, &{&1.name, &1.id})}
          />
          <.input
            field={@convert_form[:position_id]}
            type="select"
            label="Jabatan"
            prompt="— tanpa jabatan —"
            options={Enum.map(@positions, &{&1.name, &1.id})}
          />
          <.input
            field={@convert_form[:supervisor_id]}
            type="select"
            label="Atasan langsung"
            prompt="— tanpa atasan —"
            options={@supervisors}
          />
          <div class="sm:col-span-2">
            <.input
              field={@convert_form[:start_onboarding]}
              type="checkbox"
              label="Mulai onboarding karyawan baru"
            />
          </div>
          <div class="sm:col-span-2">
            <button
              type="submit"
              id="application-convert-submit"
              data-confirm="Konversi pelamar ini jadi karyawan?"
              class="btn btn-success min-h-11"
            >
              Konversi Jadi Karyawan
            </button>
          </div>
        </.form>
      </section>

      <section id="application-history" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Riwayat Tahap</h2>
        <ul class="space-y-2 pt-3 text-sm">
          <li
            :for={history <- Enum.sort_by(@application.stage_history, & &1.id)}
            id={"stage-history-#{history.id}"}
          >
            <span class="font-medium">
              {if history.from_stage,
                do: "#{Recruitment.stage_label(history.from_stage)} → ",
                else: ""}{Recruitment.stage_label(history.to_stage)}
            </span>
            · {Hris.Attendance.format_jakarta_datetime(history.inserted_at)} WIB
            <span :if={history.actor}>· {history.actor.email}</span>
            <span :if={history.note} class="block text-base-content/70">{history.note}</span>
          </li>
        </ul>
      </section>

      <section
        :if={@can_manage}
        id="application-delete-applicant"
        class="rounded-box bg-base-200/60 p-4"
      >
        <h2 class="font-semibold">Hapus Data Pelamar (Retensi)</h2>
        <p class="pt-1 text-sm text-base-content/70">
          Identitas, kontak, CV, dan catatan interview dihapus; riwayat
          tahap anonim + audit dipertahankan. Tanpa hapus otomatis.
        </p>
        <.form
          for={@delete_form}
          id="delete-applicant-form"
          phx-submit="delete_applicant"
          class="mt-3 flex flex-wrap items-end gap-2"
        >
          <.input field={@delete_form[:reason]} type="text" label="Alasan hapus" required />
          <button
            type="submit"
            id="delete-applicant-submit"
            data-confirm="Hapus data pelamar ini secara permanen?"
            class="btn btn-error btn-soft min-h-11"
          >
            Hapus Pelamar
          </button>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  defp next_stage(application) do
    pipeline = Recruitment.pipeline()
    index = Enum.find_index(pipeline, &(&1 == application.stage))

    cond do
      is_nil(index) -> nil
      application.stage in ["offer", "diterima"] -> nil
      true -> Enum.at(pipeline, index + 1)
    end
  end

  defp previous_stage(application) do
    pipeline = Recruitment.pipeline()
    index = Enum.find_index(pipeline, &(&1 == application.stage))

    cond do
      is_nil(index) or index == 0 -> nil
      application.stage == "diterima" -> nil
      true -> Enum.at(pipeline, index - 1)
    end
  end

  defp format_rupiah(amount) do
    amount
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1.")
    |> String.reverse()
  end

  defp error_message(:unauthorized), do: "Anda tidak memiliki izin untuk aksi ini."
  defp error_message(:opening_finished), do: "Lowongan sudah selesai, pipeline baca-saja."

  defp error_message(:invalid_stage_transition),
    do: "Perpindahan tahap itu tidak diizinkan (maju satu tahap, tidak melompat)."

  defp error_message(:accepted_via_offer), do: "Tahap Diterima hanya lewat offer yang diterima."
  defp error_message(:note_required), do: "Catatan/alasan wajib diisi."
  defp error_message(:already_rejected), do: "Lamaran sudah ditolak."
  defp error_message(:already_converted), do: "Pelamar sudah dikonversi jadi karyawan."
  defp error_message(:rejection_category_required), do: "Kategori alasan tolak wajib dipilih."
  defp error_message(:not_rejected), do: "Lamaran tidak dalam keadaan ditolak."
  defp error_message(:duplicate_application), do: "Ada lamaran aktif lain untuk lowongan ini."
  defp error_message(:invalid_schedule), do: "Jadwal interview tidak valid."
  defp error_message(:interviewer_not_active), do: "Interviewer harus pengguna aktif."
  defp error_message(:interview_not_scheduled), do: "Interview tidak dalam keadaan terjadwal."
  defp error_message(:interview_cancelled), do: "Interview sudah dibatalkan."

  defp error_message(:note_already_submitted),
    do: "Catatan interview sudah terkirim dan tidak bisa diubah."

  defp error_message(:not_in_test_stage), do: "Hasil tes hanya dicatat pada tahap Tes."
  defp error_message(:not_in_offer_stage), do: "Offer hanya dibuat pada tahap Offer."
  defp error_message(:offer_not_pending), do: "Offer tidak dalam keadaan diajukan."
  defp error_message(:invalid_decision), do: "Keputusan offer tidak valid."

  defp error_message(:not_accepted),
    do: "Konversi hanya untuk lamaran diterima dengan offer diterima."

  defp error_message(:already_deleted), do: "Data pelamar sudah dihapus."
  defp error_message(:delete_reason_required), do: "Alasan hapus wajib diisi."

  defp error_message(:applicant_converted),
    do: "Pelamar terkonversi tidak bisa dihapus dari rekrutmen."

  defp error_message({:storage_failed, _reason}), do: "Penyimpanan berkas gagal. Coba lagi."

  defp error_message(%Ecto.Changeset{} = changeset) do
    messages =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)

    "Data belum valid: #{messages}"
  end

  defp error_message(_other), do: "Terjadi kesalahan. Coba lagi."
end
