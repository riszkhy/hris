defmodule Hris.Appraisal do
  @moduledoc """
  Appraisal/kinerja tahunan (FR-13 Sprint 15, disetujui Riszkhy
  21 Des 2026; OI-29 1x/tahun semua status termasuk Harian +
  probation, default usulan OI-30/OI-34/OI-35).

  Alur per peserta: goals -> penilaian diri -> penilaian atasan
  (penilai snapshot; tanpa atasan/tanpa akun dialihkan HR
  berpenanda) -> tinjauan HR -> kalibrasi beralasan -> diterbitkan,
  plus terminal tidak dinilai beralasan. Nilai diri tidak masuk
  nilai akhir; nilai akhir terhitung dari nilai atasan berbobot
  (goals 40% vs aspek 60% bawaan), nilai resmi hasil kalibrasi
  bila ada. Appraisal tidak mengubah gaji/status/kontrak otomatis.

  Privasi nilai setara gaji: satu fungsi otorisasi per peserta
  `access/2` (pola `can_view?/2` dokumen Sprint 13) dipakai UI dan
  query; nilai tidak masuk dashboard/export umum/email notifikasi.
  Permission `appraisal.view`/`appraisal.manage` untuk HR, akses
  karyawan/atasan lewat hubungan karyawan. Mutasi + notifikasi
  kategori `appraisal` satu transaksi pola Sprint 12.
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User

  alias Hris.Appraisal.{
    Calibration,
    Cycle,
    CycleAspect,
    Goal,
    Participant,
    Score,
    StageHistory,
    Template,
    TemplateAspect
  }

  alias Hris.Attendance
  alias Hris.Authorization
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Repo

  @scale_labels %{
    1 => "Perlu perbaikan besar",
    2 => "Di bawah harapan",
    3 => "Sesuai harapan",
    4 => "Di atas harapan",
    5 => "Teladan"
  }

  @categories [
    "Teladan",
    "Di atas harapan",
    "Sesuai harapan",
    "Di bawah harapan",
    "Perlu perbaikan besar"
  ]

  @recommendation_categories ~w(pelatihan perpanjangan_kontrak pengembangan_karier perbaikan_kinerja tidak_ada lainnya)

  @rater_replace_categories ~w(atasan_keluar cuti_panjang konflik_kepentingan tanpa_atasan lainnya)

  @default_template_name "Template Appraisal Manufaktur"

  @default_aspects [
    {"Kualitas kerja", "Ketelitian, hasil sesuai standar, minim pengerjaan ulang", 25},
    {"Produktivitas & target", "Jumlah/kecepatan hasil terhadap target kerja", 25},
    {"Kedisiplinan & kehadiran", "Ketepatan waktu, kepatuhan jadwal shift dan aturan", 15},
    {"Keselamatan & kepatuhan prosedur (K3/SOP)", "Memakai APD, mengikuti SOP, melaporkan bahaya",
     15},
    {"Kerja sama & komunikasi", "Membantu tim, menyampaikan masalah dengan jelas", 10},
    {"Inisiatif & perbaikan", "Usulan perbaikan, belajar hal baru, kemandirian", 10}
  ]

  ## Label & konstanta

  def scale_labels, do: @scale_labels
  def scale_label(value), do: Map.get(@scale_labels, value, "-")
  def categories, do: @categories
  def recommendation_categories, do: @recommendation_categories
  def rater_replace_categories, do: @rater_replace_categories
  def default_template_name, do: @default_template_name
  def cycle_statuses, do: Cycle.statuses()
  def stages, do: Participant.stages()

  def recommendation_label("pelatihan"), do: "Pelatihan"
  def recommendation_label("perpanjangan_kontrak"), do: "Perpanjangan kontrak"
  def recommendation_label("pengembangan_karier"), do: "Pengembangan karier"
  def recommendation_label("perbaikan_kinerja"), do: "Perbaikan kinerja"
  def recommendation_label("tidak_ada"), do: "Tidak ada"
  def recommendation_label("lainnya"), do: "Lainnya"
  def recommendation_label(other), do: other

  def rater_replace_category_label("atasan_keluar"), do: "Atasan keluar/nonaktif"
  def rater_replace_category_label("cuti_panjang"), do: "Cuti panjang/berhalangan"
  def rater_replace_category_label("konflik_kepentingan"), do: "Konflik kepentingan"
  def rater_replace_category_label("tanpa_atasan"), do: "Tanpa atasan (diisi HR)"
  def rater_replace_category_label("lainnya"), do: "Lainnya"
  def rater_replace_category_label(other), do: other

  @doc "Kategori hasil dari nilai resmi (label baca, tidak memicu apa pun)."
  def category_for_score(nil), do: nil

  def category_for_score(%Decimal{} = score) do
    cond do
      Decimal.compare(score, Decimal.new("4.50")) != :lt -> "Teladan"
      Decimal.compare(score, Decimal.new("3.50")) != :lt -> "Di atas harapan"
      Decimal.compare(score, Decimal.new("2.50")) != :lt -> "Sesuai harapan"
      Decimal.compare(score, Decimal.new("1.50")) != :lt -> "Di bawah harapan"
      true -> "Perlu perbaikan besar"
    end
  end

  @doc "Format nilai desimal Indonesia: 4,25. Kosong tampil strip."
  def format_score(nil), do: "—"

  def format_score(%Decimal{} = score) do
    score |> Decimal.round(2) |> Decimal.to_string() |> String.replace(".", ",")
  end

  def format_score(value) when is_number(value),
    do: value |> Decimal.from_float() |> format_score()

  ## Permission & hubungan karyawan

  @doc "True bila actor boleh melihat appraisal semua karyawan (manage mengimplikasikan baca)."
  def can_view?(actor),
    do:
      Authorization.can?(actor, "appraisal.view") or Authorization.can?(actor, "appraisal.manage")

  def can_manage?(actor), do: Authorization.can?(actor, "appraisal.manage")

  @doc "Data karyawan terhubung akun actor, atau nil."
  def employee_for_actor(%User{id: user_id}) do
    Repo.one(from e in Employee, where: e.user_id == ^user_id)
  end

  def employee_for_actor(_actor), do: nil

  @doc """
  Bendera menu sidebar: `employee` bila akun terhubung karyawan
  (Appraisal Saya), `atasan` bila punya bawahan langsung atau
  menjadi penilai peserta siklus berjalan/kalibrasi (Appraisal
  Bawahan). Bottom nav mobile tetap 6 menu.
  """
  def menu_flags(%User{status: "aktif"} = user) do
    case employee_for_actor(user) do
      nil ->
        %{employee: false, atasan: false}

      employee ->
        has_subordinates =
          Repo.exists?(
            from e in Employee, where: e.supervisor_id == ^employee.id and e.active == true
          )

        is_rater =
          Repo.exists?(
            from p in Participant,
              join: c in Cycle,
              on: c.id == p.cycle_id,
              where:
                p.rater_employee_id == ^employee.id and
                  c.status in ["berjalan", "kalibrasi"]
          )

        %{employee: true, atasan: has_subordinates or is_rater}
    end
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc """
  Satu fungsi otorisasi per peserta (spesifikasi §7.2), dipakai UI,
  query, dan export. Mengembalikan peta boolean per jenis data:
  goals draf hanya penulisnya; penilaian diri belum terkirim hanya
  karyawan; nilai atasan tidak terlihat karyawan sebelum terbit;
  nilai akhir/kalibrasi belum terbit hanya HR; atasan saat ini yang
  bukan penilai baru melihat hasil sesudah terbit; alasan tidak
  dinilai hanya HR.
  """
  def access(actor, participant)

  def access(%User{status: "aktif"} = actor, %Participant{} = participant) do
    employee = Repo.get(Employee, participant.employee_id)
    hr_view = can_view?(actor)
    hr_manage = can_manage?(actor)
    self = employee != nil and employee.user_id == actor.id

    rater =
      participant.rater_employee_id != nil and
        Repo.exists?(
          from e in Employee,
            where: e.id == ^participant.rater_employee_id and e.user_id == ^actor.id
        )

    current_supervisor =
      employee != nil and employee.supervisor_id != nil and
        Repo.exists?(
          from e in Employee,
            where: e.id == ^employee.supervisor_id and e.user_id == ^actor.id
        )

    published = participant.stage == "diterbitkan"
    not_rated = participant.stage == "tidak_dinilai"

    view_participant =
      hr_view or self or rater or (current_supervisor and (published or not_rated))

    view_goals_draft =
      participant.goals_status == "draf" and participant.goals_author_user_id == actor.id

    view_goals =
      view_goals_draft or
        (participant.goals_status in ["diajukan", "disetujui", "dikembalikan", "tanpa_goals"] and
           (hr_view or self or rater or (current_supervisor and published)))

    self_sent = participant.self_submitted_at != nil or participant.self_skipped_without_account

    view_self_scores =
      self or ((rater or hr_view) and self_sent) or (current_supervisor and published)

    view_supervisor_scores =
      hr_view or rater or ((self or current_supervisor) and published)

    view_final = hr_view or ((self or rater or current_supervisor) and published)

    %{
      hr_view: hr_view,
      hr_manage: hr_manage,
      self: self,
      rater: rater,
      current_supervisor: current_supervisor,
      published: published,
      view_participant: view_participant,
      view_goals_draft: view_goals_draft,
      view_goals: view_goals,
      view_self_scores: view_self_scores,
      view_self_status: hr_view or rater or self,
      view_supervisor_scores: view_supervisor_scores,
      view_final: view_final,
      view_calibration_reason: view_final,
      view_response: hr_view or self or rater or current_supervisor,
      view_not_rated_reason: hr_view,
      view_history: view_participant
    }
  end

  def access(_actor, _participant) do
    %{
      hr_view: false,
      hr_manage: false,
      self: false,
      rater: false,
      current_supervisor: false,
      published: false,
      view_participant: false,
      view_goals_draft: false,
      view_goals: false,
      view_self_scores: false,
      view_self_status: false,
      view_supervisor_scores: false,
      view_final: false,
      view_calibration_reason: false,
      view_response: false,
      view_not_rated_reason: false,
      view_history: false
    }
  end

  ## Template

  @doc """
  Seed template bawaan manufaktur idempoten (bootstrap pola shift):
  hanya dibuat bila belum ada template bernama itu; suntingan HR
  tidak pernah ditimpa.
  """
  def seed_default_template! do
    case Repo.get_by(Template, name: @default_template_name) do
      %Template{} = template ->
        Repo.preload(template, :aspects)

      nil ->
        {:ok, template} =
          Repo.transaction(fn ->
            {:ok, template} =
              %Template{}
              |> Template.changeset(%{
                name: @default_template_name,
                description:
                  "Template bawaan appraisal tahunan manufaktur (OI-30): 6 aspek, skala 1-5.",
                active: true
              })
              |> Repo.insert()

            @default_aspects
            |> Enum.with_index()
            |> Enum.each(fn {{name, description, weight}, index} ->
              {:ok, _aspect} =
                %TemplateAspect{template_id: template.id}
                |> TemplateAspect.changeset(%{
                  name: name,
                  description: description,
                  weight: weight,
                  position: index
                })
                |> Repo.insert()
            end)

            template
          end)

        Repo.preload(template, :aspects)
    end
  end

  def list_templates(actor) do
    if can_view?(actor) do
      Repo.all(
        from t in Template,
          order_by: [desc: t.active, asc: t.name],
          preload: [:aspects]
      )
    else
      []
    end
  end

  def get_template(actor, id) do
    if can_view?(actor) do
      case Repo.get(Template, id) do
        nil -> nil
        template -> Repo.preload(template, :aspects)
      end
    end
  end

  @doc """
  Buat template + aspek. `attrs["aspects"]` daftar peta
  name/description/weight; jumlah bobot wajib 100.
  """
  def create_template(actor, attrs) do
    if can_manage?(actor) do
      with {:ok, aspects} <- normalize_aspects(attrs["aspects"] || attrs[:aspects]) do
        Repo.transaction(fn ->
          case %Template{created_by_id: actor.id}
               |> Template.changeset(template_attrs(attrs))
               |> Repo.insert() do
            {:ok, template} ->
              insert_template_aspects!(template, aspects)
              Repo.preload(template, :aspects)

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
      end
    else
      {:error, :unauthorized}
    end
  end

  @doc "Ubah template + ganti aspeknya. Siklus yang sudah dibuat tidak berubah (salinan)."
  def update_template(actor, %Template{} = template, attrs) do
    if can_manage?(actor) do
      with {:ok, aspects} <- normalize_aspects(attrs["aspects"] || attrs[:aspects]) do
        Repo.transaction(fn ->
          case template |> Template.changeset(template_attrs(attrs)) |> Repo.update() do
            {:ok, template} ->
              Repo.delete_all(from a in TemplateAspect, where: a.template_id == ^template.id)
              insert_template_aspects!(template, aspects)
              Repo.preload(template, :aspects, force: true)

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
      end
    else
      {:error, :unauthorized}
    end
  end

  @doc "Hapus template; yang sudah dipakai siklus hanya bisa dinonaktifkan."
  def delete_template(actor, %Template{} = template) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      Repo.exists?(from c in Cycle, where: c.template_id == ^template.id) ->
        {:error, :template_in_use}

      true ->
        Repo.delete(template)
    end
  end

  defp template_attrs(attrs) do
    %{
      "name" => attrs["name"] || attrs[:name],
      "description" => attrs["description"] || attrs[:description],
      "active" => parse_boolean(attrs["active"] || attrs[:active], true)
    }
  end

  defp insert_template_aspects!(template, aspects) do
    aspects
    |> Enum.with_index()
    |> Enum.each(fn {aspect, index} ->
      {:ok, _} =
        %TemplateAspect{template_id: template.id}
        |> TemplateAspect.changeset(Map.put(aspect, "position", index))
        |> Repo.insert()
    end)
  end

  # Normalisasi daftar aspek dari form: buang baris kosong, bobot
  # integer 0-100, minimal satu aspek, jumlah bobot wajib 100.
  defp normalize_aspects(aspects) when is_map(aspects) do
    aspects
    |> Enum.sort_by(fn {key, _} -> parse_integer(key) || 0 end)
    |> Enum.map(fn {_key, value} -> value end)
    |> normalize_aspects()
  end

  defp normalize_aspects(aspects) when is_list(aspects) do
    normalized =
      aspects
      |> Enum.map(fn aspect ->
        %{
          "name" => trim(aspect["name"] || aspect[:name]),
          "description" => trim(aspect["description"] || aspect[:description]),
          "weight" => parse_integer(aspect["weight"] || aspect[:weight])
        }
      end)
      |> Enum.reject(&(&1["name"] in [nil, ""]))

    cond do
      normalized == [] ->
        {:error, :aspects_required}

      Enum.any?(normalized, &(&1["weight"] == nil or &1["weight"] < 0 or &1["weight"] > 100)) ->
        {:error, :aspect_weight_invalid}

      Enum.sum(Enum.map(normalized, & &1["weight"])) != 100 ->
        {:error, :aspects_weight_must_100}

      true ->
        {:ok, normalized}
    end
  end

  defp normalize_aspects(_aspects), do: {:error, :aspects_required}

  ## Siklus

  def list_cycles(actor) do
    if can_view?(actor) do
      Repo.all(
        from c in Cycle,
          order_by: [desc: c.year, desc: c.inserted_at, desc: c.id],
          preload: [:template, :aspects]
      )
    else
      []
    end
  end

  def get_cycle(actor, id) do
    if can_view?(actor) do
      case Repo.get(Cycle, id) do
        nil -> nil
        cycle -> Repo.preload(cycle, [:template, :aspects])
      end
    end
  end

  defp get_cycle!(id), do: Cycle |> Repo.get!(id) |> Repo.preload([:template, :aspects])

  @doc "Buat siklus draf; aspek template disalin ke siklus saat itu juga."
  def create_cycle(actor, attrs) do
    if can_manage?(actor) do
      template_id = parse_integer(attrs["template_id"] || attrs[:template_id])
      template = template_id && Repo.get(Template, template_id)

      cond do
        template == nil ->
          {:error, :template_not_found}

        not template.active ->
          {:error, :template_inactive}

        true ->
          Repo.transaction(fn ->
            changeset =
              %Cycle{created_by_id: actor.id, status: "draf"}
              |> Cycle.changeset(cycle_attrs(attrs))

            case Repo.insert(changeset) do
              {:ok, cycle} ->
                copy_template_aspects!(cycle, template)
                get_cycle!(cycle.id)

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end)
      end
    else
      {:error, :unauthorized}
    end
  end

  @doc """
  Ubah siklus: draf semua kolom (ganti template = salin ulang
  aspek); berjalan/kalibrasi hanya batas waktu tahap;
  diterbitkan/ditutup terkunci.
  """
  def update_cycle(actor, %Cycle{} = cycle, attrs) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status in ["diterbitkan", "ditutup"] ->
        {:error, :cycle_locked}

      cycle.status in ["berjalan", "kalibrasi"] ->
        deadline_attrs =
          Map.take(cycle_attrs(attrs), [
            "goals_deadline",
            "self_deadline",
            "supervisor_deadline",
            "calibration_deadline"
          ])

        merged =
          Map.merge(
            %{
              "name" => cycle.name,
              "year" => cycle.year,
              "template_id" => cycle.template_id,
              "goals_weight" => cycle.goals_weight,
              "aspects_weight" => cycle.aspects_weight,
              "period_start" => cycle.period_start,
              "period_end" => cycle.period_end
            },
            deadline_attrs
          )

        case cycle |> Cycle.changeset(merged) |> Repo.update() do
          {:ok, cycle} -> {:ok, Repo.preload(cycle, [:template, :aspects], force: true)}
          {:error, changeset} -> {:error, changeset}
        end

      true ->
        template_id =
          parse_integer(attrs["template_id"] || attrs[:template_id]) || cycle.template_id

        template = Repo.get(Template, template_id)

        cond do
          template == nil ->
            {:error, :template_not_found}

          template_id != cycle.template_id and not template.active ->
            {:error, :template_inactive}

          true ->
            Repo.transaction(fn ->
              case cycle |> Cycle.changeset(cycle_attrs(attrs)) |> Repo.update() do
                {:ok, cycle} ->
                  if template_id != cycle.template_id or
                       Repo.aggregate(
                         from(a in CycleAspect, where: a.cycle_id == ^cycle.id),
                         :count
                       ) == 0 do
                    Repo.delete_all(from a in CycleAspect, where: a.cycle_id == ^cycle.id)
                    copy_template_aspects!(cycle, template)
                  end

                  get_cycle!(cycle.id)

                {:error, changeset} ->
                  Repo.rollback(changeset)
              end
            end)
        end
    end
  end

  @doc "Ubah salinan aspek siklus; hanya saat draf, jumlah bobot wajib 100."
  def update_cycle_aspects(actor, %Cycle{} = cycle, aspects_attrs) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "draf" ->
        {:error, :cycle_locked}

      true ->
        with {:ok, aspects} <- normalize_aspects(aspects_attrs) do
          Repo.transaction(fn ->
            Repo.delete_all(from a in CycleAspect, where: a.cycle_id == ^cycle.id)

            aspects
            |> Enum.with_index()
            |> Enum.each(fn {aspect, index} ->
              {:ok, _} =
                %CycleAspect{cycle_id: cycle.id}
                |> CycleAspect.changeset(Map.put(aspect, "position", index))
                |> Repo.insert()
            end)

            get_cycle!(cycle.id)
          end)
        end
    end
  end

  @doc "Hapus siklus draf (belum ada peserta/nilai). Siklus berjalan tidak bisa dihapus."
  def delete_cycle(actor, %Cycle{} = cycle) do
    cond do
      not can_manage?(actor) -> {:error, :unauthorized}
      cycle.status != "draf" -> {:error, :cycle_locked}
      true -> Repo.delete(cycle)
    end
  end

  defp cycle_attrs(attrs) do
    %{
      "name" => attrs["name"] || attrs[:name],
      "year" => parse_integer(attrs["year"] || attrs[:year]),
      "period_start" => attrs["period_start"] || attrs[:period_start],
      "period_end" => attrs["period_end"] || attrs[:period_end],
      "template_id" => parse_integer(attrs["template_id"] || attrs[:template_id]),
      "goals_weight" => parse_integer(attrs["goals_weight"] || attrs[:goals_weight]) || 40,
      "aspects_weight" => parse_integer(attrs["aspects_weight"] || attrs[:aspects_weight]) || 60,
      "goals_deadline" => empty_to_nil(attrs["goals_deadline"] || attrs[:goals_deadline]),
      "self_deadline" => empty_to_nil(attrs["self_deadline"] || attrs[:self_deadline]),
      "supervisor_deadline" =>
        empty_to_nil(attrs["supervisor_deadline"] || attrs[:supervisor_deadline]),
      "calibration_deadline" =>
        empty_to_nil(attrs["calibration_deadline"] || attrs[:calibration_deadline])
    }
  end

  defp copy_template_aspects!(cycle, template) do
    template = Repo.preload(template, :aspects)

    Enum.each(template.aspects, fn aspect ->
      {:ok, _} =
        %CycleAspect{cycle_id: cycle.id}
        |> CycleAspect.changeset(%{
          name: aspect.name,
          description: aspect.description,
          weight: aspect.weight,
          position: aspect.position
        })
        |> Repo.insert()
    end)
  end

  @doc """
  Buka siklus (draf -> berjalan): snapshot semua karyawan aktif
  semua status termasuk Harian + probation, penilai atasan
  snapshot (tanpa atasan/tanpa akun aktif = HR berpenanda),
  tahap diri dilewati berpenanda untuk peserta tanpa akun.
  Satu transaksi bersama notifikasi siklus dibuka.
  """
  def open_cycle(actor, %Cycle{} = cycle) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "draf" ->
        {:error, :invalid_cycle_transition}

      aspect_weight_sum(cycle.id) != 100 ->
        {:error, :aspects_weight_must_100}

      true ->
        Notifications.transact(fn ->
          changeset =
            cycle
            |> Cycle.changeset(%{
              "name" => cycle.name,
              "year" => cycle.year,
              "template_id" => cycle.template_id,
              "goals_weight" => cycle.goals_weight,
              "aspects_weight" => cycle.aspects_weight
            })
            |> Ecto.Changeset.change(%{
              status: "berjalan",
              opened_by_id: actor.id,
              opened_at: Attendance.utc_now()
            })

          case Repo.update(changeset) do
            {:ok, cycle} ->
              employees =
                Repo.all(
                  from e in Employee,
                    where: e.active == true,
                    order_by: [asc: e.name],
                    preload: [:department, :position, :supervisor]
                )

              participants = Enum.map(employees, &snapshot_participant!(cycle, &1, actor, false))
              notify_cycle_opened(cycle, participants, actor)
              {:ok, get_cycle!(cycle.id)}

            {:error, changeset} ->
              if Keyword.has_key?(changeset.errors, :year) do
                {:error, :active_cycle_exists}
              else
                {:error, changeset}
              end
          end
        end)
    end
  end

  defp aspect_weight_sum(cycle_id) do
    Repo.one(
      from a in CycleAspect,
        where: a.cycle_id == ^cycle_id,
        select: coalesce(sum(a.weight), 0)
    ) || 0
  end

  # Snapshot satu peserta. Penilai hanya atasan aktif berakun aktif
  # dan bukan diri sendiri; selain itu tanpa atasan berpenanda HR.
  defp snapshot_participant!(cycle, employee, actor, added_manually) do
    supervisor = employee.supervisor

    rater =
      cond do
        supervisor == nil -> nil
        supervisor.id == employee.id -> nil
        not supervisor.active -> nil
        Notifications.active_user_id_for_employee(supervisor.id) == nil -> nil
        true -> supervisor
      end

    self_skipped = Notifications.active_user_id_for_employee(employee.id) == nil

    {:ok, participant} =
      %Participant{
        cycle_id: cycle.id,
        employee_id: employee.id,
        rater_employee_id: rater && rater.id,
        goals_author_user_id: nil,
        last_stage_by_id: actor && actor.id
      }
      |> Ecto.Changeset.change(%{
        employee_status_snapshot: employee.status,
        department_id_snapshot: employee.department_id,
        department_name_snapshot: employee.department && employee.department.name,
        position_name_snapshot: employee.position && employee.position.name,
        without_supervisor: rater == nil,
        added_manually: added_manually,
        self_skipped_without_account: self_skipped,
        stage: "goals",
        goals_status: "belum",
        last_stage_at: Attendance.utc_now()
      })
      |> Repo.insert()

    history!(
      participant,
      if(added_manually, do: "ditambah_manual", else: "snapshot"),
      actor,
      to_stage: "goals"
    )

    if self_skipped do
      history!(participant, "diri_dilewati", actor,
        reason: "Karyawan belum terhubung akun aktif; penilaian diri dilewati berpenanda."
      )
    end

    participant
  end

  defp notify_cycle_opened(cycle, participants, actor) do
    # Satu notifikasi per penerima (dedupe per siklus + penerima);
    # peserta yang juga penilai menerima satu kabar berisi kedua peran.
    recipients =
      Enum.reduce(participants, %{}, fn participant, acc ->
        acc =
          case Notifications.active_user_id_for_employee(participant.employee_id) do
            nil -> acc
            user_id -> Map.put_new(acc, user_id, "/appraisal-saya?peserta=#{participant.id}")
          end

        case Notifications.active_user_id_for_employee(participant.rater_employee_id) do
          nil -> acc
          user_id -> Map.put_new(acc, user_id, "/atasan/appraisal/#{participant.id}")
        end
      end)

    Enum.each(recipients, fn {user_id, path} ->
      if user_id != actor.id do
        {:ok, _} =
          Notifications.notify([user_id], %{
            event_type: "appraisal_cycle_opened",
            category: "appraisal",
            title: "Siklus appraisal dibuka",
            body:
              "Siklus #{cycle.name} dibuka. Susun goals dan isi penilaian sesuai tahap Anda; perhatikan batas waktu tiap tahap di HRIS.",
            path: path,
            entity_type: "appraisal_cycle",
            entity_id: cycle.id,
            dedupe_key: "appraisal_cycle_opened:#{cycle.id}"
          })
      end
    end)
  end

  @doc "Tambah peserta manual selama siklus berjalan (karyawan masuk belakangan)."
  def add_participant(actor, %Cycle{} = cycle, employee_id) do
    employee_id = parse_integer(employee_id)
    employee = employee_id && Repo.get(Employee, employee_id)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "berjalan" ->
        {:error, :invalid_cycle_transition}

      employee == nil or not employee.active ->
        {:error, :employee_not_found}

      Repo.exists?(
        from p in Participant,
          where: p.cycle_id == ^cycle.id and p.employee_id == ^employee.id
      ) ->
        {:error, :already_participant}

      true ->
        Notifications.transact(fn ->
          employee = Repo.preload(employee, [:department, :position, :supervisor])
          participant = snapshot_participant!(cycle, employee, actor, true)

          attrs = %{
            event_type: "appraisal_participant_added",
            category: "appraisal",
            title: "Anda peserta siklus appraisal",
            body:
              "Anda ditambahkan sebagai peserta siklus #{cycle.name}. Susun goals dan isi penilaian sesuai tahap Anda di HRIS.",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_participant_added:#{participant.id}"
          }

          notify_employee(participant, Map.put(attrs, :path, self_path(participant)), actor)
          notify_rater(participant, Map.put(attrs, :path, rater_path(participant)), actor)
          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc "Karyawan aktif yang belum jadi peserta siklus (pilihan tambah manual)."
  def addable_employees(cycle) do
    Repo.all(
      from e in Employee,
        left_join: p in Participant,
        on: p.cycle_id == ^cycle.id and p.employee_id == e.id,
        where: e.active == true and is_nil(p.id),
        order_by: [asc: e.name]
    )
  end

  @doc "Pilihan penilai pengganti: karyawan aktif berakun aktif."
  def rater_options do
    Repo.all(
      from e in Employee,
        join: u in User,
        on: u.id == e.user_id,
        where: e.active == true and u.status == "aktif",
        order_by: [asc: e.name],
        select: {fragment("? || ' (' || ? || ')'", e.name, e.employee_code), e.id}
    )
  end

  @doc """
  Ganti penilai peserta beralasan (OI-34) sebelum penilaian atasan
  dikirim. `new_rater_employee_id` kosong berarti HR mengambil
  alih berpenanda tanpa atasan. Penilai lama kehilangan akses
  seketika; draf penilaian atasan lama dihapus.
  """
  def replace_rater(actor, %Participant{} = participant, new_rater_employee_id, category, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    new_rater_id = parse_integer(new_rater_employee_id)
    new_rater = new_rater_id && Repo.get(Employee, new_rater_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status not in ["berjalan", "kalibrasi"] ->
        {:error, :cycle_locked}

      participant.stage in ["tinjauan_hr", "kalibrasi", "diterbitkan", "tidak_dinilai"] or
          participant.supervisor_submitted_at != nil ->
        {:error, :supervisor_already_submitted}

      category not in @rater_replace_categories ->
        {:error, :reason_category_required}

      reason in [nil, ""] ->
        {:error, :reason_required}

      new_rater_id != nil and (new_rater == nil or not new_rater.active) ->
        {:error, :employee_not_found}

      new_rater_id != nil and new_rater_id == participant.employee_id ->
        {:error, :rater_is_self}

      new_rater_id != nil and
          Notifications.active_user_id_for_employee(new_rater_id) == nil ->
        {:error, :rater_without_account}

      new_rater_id == participant.rater_employee_id ->
        {:error, :rater_unchanged}

      true ->
        Notifications.transact(fn ->
          old_rater_id = participant.rater_employee_id
          old_rater = old_rater_id && Repo.get(Employee, old_rater_id)
          employee = Repo.get!(Employee, participant.employee_id)

          # Draf penilai lama tidak diteruskan ke penilai baru.
          Repo.delete_all(
            from s in Score,
              where: s.participant_id == ^participant.id and s.rater_kind == "atasan"
          )

          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              rater_employee_id: new_rater_id,
              without_supervisor: new_rater_id == nil,
              supervisor_comment: nil,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "penilai_diganti", actor,
              reason_category: category,
              reason:
                "Penilai #{employee.name}: #{(old_rater && old_rater.name) || "HR (tanpa atasan)"} -> #{(new_rater && new_rater.name) || "HR (tanpa atasan)"}. #{reason}"
            )

          attrs = %{
            event_type: "appraisal_rater_replaced",
            category: "appraisal",
            title: "Penilai appraisal diganti",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_rater_replaced:#{participant.id}:#{history.id}"
          }

          if new_rater_id do
            notify_employee_id(
              new_rater_id,
              Map.merge(attrs, %{
                body:
                  "Anda ditunjuk penilai appraisal #{employee.name} pada siklus #{cycle.name}. Buka Appraisal Bawahan untuk melihat tahapnya.",
                path: rater_path(participant)
              }),
              actor
            )
          end

          if old_rater_id do
            notify_employee_id(
              old_rater_id,
              Map.merge(attrs, %{
                body:
                  "Tugas penilaian appraisal #{employee.name} pada siklus #{cycle.name} berpindah ke penilai lain.",
                path: "/atasan/appraisal"
              }),
              actor
            )
          end

          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc "Aktifkan kembali tahap diri peserta tanpa akun yang kini berakun aktif."
  def reactivate_self_stage(
        actor,
        %Participant{} = participant,
        today \\ Attendance.jakarta_today()
      ) do
    cycle = Repo.get!(Cycle, participant.cycle_id)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      not participant.self_skipped_without_account ->
        {:error, :self_not_skipped}

      cycle.status != "berjalan" ->
        {:error, :cycle_locked}

      participant.stage != "penilaian_atasan" or participant.supervisor_submitted_at != nil ->
        {:error, :invalid_stage}

      Notifications.active_user_id_for_employee(participant.employee_id) == nil ->
        {:error, :employee_without_account}

      cycle.self_deadline != nil and Date.compare(today, cycle.self_deadline) == :gt ->
        {:error, :self_deadline_passed}

      true ->
        Notifications.transact(fn ->
          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              self_skipped_without_account: false,
              stage: "penilaian_diri",
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history = history!(participant, "diri_diaktifkan", actor, to_stage: "penilaian_diri")

          notify_employee(
            participant,
            %{
              event_type: "appraisal_cycle_opened",
              category: "appraisal",
              title: "Penilaian diri appraisal dibuka untuk Anda",
              body:
                "Akun Anda sudah terhubung; isi penilaian diri siklus #{cycle.name} di Appraisal Saya sebelum batas waktunya.",
              path: self_path(participant),
              entity_type: "appraisal_participant",
              entity_id: participant.id,
              dedupe_key: "appraisal_self_reactivated:#{participant.id}:#{history.id}"
            },
            actor
          )

          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc "Masuk tahap kalibrasi siklus: pengisian diri/atasan terkunci (susulan per peserta)."
  def start_calibration(actor, %Cycle{} = cycle) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "berjalan" ->
        {:error, :invalid_cycle_transition}

      true ->
        case cycle
             |> Ecto.Changeset.change(%{status: "kalibrasi"})
             |> Repo.update() do
          {:ok, cycle} -> {:ok, get_cycle!(cycle.id)}
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  @doc """
  Terbitkan massal: siklus kalibrasi -> diterbitkan, semua peserta
  tahap kalibrasi diterbitkan. Peserta belum siap tetap menunggu
  keputusan HR (susulan/tidak dinilai) sebelum siklus ditutup.
  """
  def publish_cycle(actor, %Cycle{} = cycle) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "kalibrasi" ->
        {:error, :invalid_cycle_transition}

      true ->
        Notifications.transact(fn ->
          participants =
            Repo.all(
              from p in Participant,
                where: p.cycle_id == ^cycle.id and p.stage == "kalibrasi",
                order_by: [asc: p.id]
            )

          Enum.each(participants, &publish_participant!(actor, cycle, &1))

          {:ok, cycle} =
            cycle
            |> Ecto.Changeset.change(%{
              status: "diterbitkan",
              published_at: Attendance.utc_now()
            })
            |> Repo.update()

          {:ok, get_cycle!(cycle.id)}
        end)
    end
  end

  @doc "Tutup siklus: semua peserta harus terbit atau tidak dinilai beralasan."
  def close_cycle(actor, %Cycle{} = cycle) do
    pending =
      Repo.aggregate(
        from(p in Participant,
          where: p.cycle_id == ^cycle.id and p.stage not in ["diterbitkan", "tidak_dinilai"]
        ),
        :count
      )

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status != "diterbitkan" ->
        {:error, :invalid_cycle_transition}

      pending > 0 ->
        {:error, {:participants_pending, pending}}

      true ->
        Notifications.transact(fn ->
          {:ok, cycle} =
            cycle
            |> Ecto.Changeset.change(%{
              status: "ditutup",
              closed_by_id: actor.id,
              closed_at: Attendance.utc_now()
            })
            |> Repo.update()

          Events.notify_permission_holders(
            "appraisal.view",
            %{
              event_type: "appraisal_cycle_closed",
              category: "appraisal",
              title: "Siklus appraisal ditutup",
              body: "Siklus #{cycle.name} ditutup. Hasil tersimpan sebagai riwayat per karyawan.",
              path: "/hr/appraisal/#{cycle.id}",
              entity_type: "appraisal_cycle",
              entity_id: cycle.id,
              dedupe_key: "appraisal_cycle_closed:#{cycle.id}"
            },
            exclude_user_ids: [actor.id]
          )

          {:ok, get_cycle!(cycle.id)}
        end)
    end
  end

  ## Peserta: query & progres

  def list_participants(actor, %Cycle{} = cycle, filters \\ %{}) do
    if can_view?(actor) do
      Participant
      |> where([p], p.cycle_id == ^cycle.id)
      |> filter_participant_department(filters["department_id"] || filters[:department_id])
      |> filter_participant_status(filters["status"] || filters[:status])
      |> filter_participant_stage(filters["stage"] || filters[:stage])
      |> filter_participant_category(filters["category"] || filters[:category])
      |> join(:inner, [p], e in assoc(p, :employee))
      |> filter_participant_search(filters["search"] || filters[:search])
      |> order_by([p, e], asc: e.name)
      |> preload([:employee, :rater_employee])
      |> Repo.all()
    else
      []
    end
  end

  defp filter_participant_department(query, nil), do: query
  defp filter_participant_department(query, ""), do: query

  defp filter_participant_department(query, department_id) do
    case parse_integer(department_id) do
      nil -> query
      id -> where(query, [p], p.department_id_snapshot == ^id)
    end
  end

  defp filter_participant_status(query, status) when status in ["tetap", "kontrak", "harian"] do
    where(query, [p], p.employee_status_snapshot == ^status)
  end

  defp filter_participant_status(query, _status), do: query

  defp filter_participant_stage(query, stage)
       when stage in ~w(goals penilaian_diri penilaian_atasan tinjauan_hr kalibrasi diterbitkan tidak_dinilai) do
    where(query, [p], p.stage == ^stage)
  end

  defp filter_participant_stage(query, _stage), do: query

  defp filter_participant_category(query, category) when category in @categories do
    where(query, [p], p.category == ^category)
  end

  defp filter_participant_category(query, _category), do: query

  defp filter_participant_search(query, search) when is_binary(search) and search != "" do
    pattern = "%#{String.replace(search, ["%", "_"], "")}%"
    where(query, [p, e], ilike(e.name, ^pattern) or ilike(e.employee_code, ^pattern))
  end

  defp filter_participant_search(query, _search), do: query

  @doc "Peserta bila actor berhak melihatnya menurut `access/2`, selain itu nil."
  def get_participant(actor, id) do
    case parse_integer(id) && Repo.get(Participant, parse_integer(id)) do
      nil ->
        nil

      false ->
        nil

      participant ->
        if access(actor, participant).view_participant do
          preload_participant(participant)
        end
    end
  end

  defp preload_participant(participant) do
    Repo.preload(
      participant,
      [
        :cycle,
        :employee,
        :rater_employee,
        :goals,
        :scores,
        :calibrations,
        stage_history: [:actor]
      ],
      force: true
    )
  end

  @doc """
  Detail peserta terfilter `access/2`: goals/nilai/kalibrasi/
  riwayat hanya dimuat sesuai hak actor. Satu sumber untuk layar
  HR, Appraisal Saya, dan Appraisal Bawahan.
  """
  def participant_detail(actor, %Participant{} = participant) do
    access = access(actor, participant)
    participant = preload_participant(participant)
    cycle = Repo.preload(participant.cycle, :aspects)

    goals = if access.view_goals, do: participant.goals, else: []

    scores =
      Enum.filter(participant.scores, fn score ->
        case score.rater_kind do
          "diri" -> access.view_self_scores
          "atasan" -> access.view_supervisor_scores
        end
      end)

    calibrations = if access.view_calibration_reason, do: participant.calibrations, else: []

    history =
      participant.stage_history
      |> Enum.sort_by(& &1.id)
      |> Enum.filter(fn entry ->
        access.hr_view or entry.action not in ["tidak_dinilai", "penilai_diganti"]
      end)
      |> Enum.map(fn entry ->
        if access.hr_view, do: entry, else: %{entry | reason: nil, reason_category: nil}
      end)

    %{
      access: access,
      participant: participant,
      cycle: cycle,
      aspects: cycle.aspects,
      goals: goals,
      scores: scores,
      self_scores: score_map(scores, "diri"),
      supervisor_scores: score_map(scores, "atasan"),
      calibrations: Enum.sort_by(calibrations, & &1.id),
      history: history
    }
  end

  defp score_map(scores, rater_kind) do
    scores
    |> Enum.filter(&(&1.rater_kind == rater_kind))
    |> Map.new(fn score ->
      key =
        case score.kind do
          "aspek" -> {:aspek, score.cycle_aspect_id}
          "goal" -> {:goal, score.goal_id}
        end

      {key, score}
    end)
  end

  @doc "Partisipasi appraisal karyawan actor (Appraisal Saya), siklus terbaru dulu."
  def my_participations(actor) do
    case employee_for_actor(actor) do
      nil ->
        []

      employee ->
        Repo.all(
          from p in Participant,
            join: c in Cycle,
            on: c.id == p.cycle_id,
            where: p.employee_id == ^employee.id,
            order_by: [desc: c.year, desc: p.id],
            preload: [:cycle, :employee, :rater_employee]
        )
    end
  end

  @doc "Peserta yang dinilai actor sebagai penilai snapshot/pengganti."
  def rater_participations(actor) do
    case employee_for_actor(actor) do
      nil ->
        []

      employee ->
        Repo.all(
          from p in Participant,
            join: c in Cycle,
            on: c.id == p.cycle_id,
            where: p.rater_employee_id == ^employee.id,
            order_by: [desc: c.year, asc: p.id],
            preload: [:cycle, :employee, :rater_employee]
        )
    end
  end

  @doc """
  Hasil terbit bawahan langsung saat ini yang bukan tugas penilaian
  actor (atasan baru melihat hasil terbit untuk tindak lanjut).
  """
  def published_subordinate_participations(actor) do
    case employee_for_actor(actor) do
      nil ->
        []

      employee ->
        Repo.all(
          from p in Participant,
            join: e in Employee,
            on: e.id == p.employee_id,
            join: c in Cycle,
            on: c.id == p.cycle_id,
            where:
              e.supervisor_id == ^employee.id and p.stage == "diterbitkan" and
                (is_nil(p.rater_employee_id) or p.rater_employee_id != ^employee.id),
            order_by: [desc: c.year, asc: e.name],
            preload: [:cycle, :employee, :rater_employee]
        )
    end
  end

  @doc """
  Riwayat appraisal per karyawan lintas siklus: hanya hasil terbit
  (tidak dinilai tampil untuk HR + karyawan sendiri tanpa alasan).
  Hak: HR view, karyawan sendiri, atasan saat ini, atau penilai
  siklus itu (hanya baris tugasnya).
  """
  def history_for_employee(actor, employee_id) do
    employee = employee_id && Repo.get(Employee, parse_integer(employee_id) || 0)
    actor_employee = employee_for_actor(actor)

    if employee == nil do
      []
    else
      hr = can_view?(actor)
      self = employee.user_id != nil and actor != nil and employee.user_id == actor.id

      current_supervisor =
        actor_employee != nil and employee.supervisor_id == actor_employee.id

      rows =
        Repo.all(
          from p in Participant,
            join: c in Cycle,
            on: c.id == p.cycle_id,
            where: p.employee_id == ^employee.id,
            order_by: [desc: c.year, desc: p.id],
            preload: [:cycle, :employee, :rater_employee]
        )

      Enum.filter(rows, fn participant ->
        cond do
          participant.stage == "diterbitkan" ->
            hr or self or current_supervisor or
              (actor_employee != nil and participant.rater_employee_id == actor_employee.id)

          participant.stage == "tidak_dinilai" ->
            hr or self

          true ->
            false
        end
      end)
    end
  end

  @doc """
  Progres siklus sebagai hitungan per tahap (tanpa nilai): total,
  goals disetujui, diri terkirim/dilewati, atasan terkirim, terbit,
  tidak dinilai, lewat batas tahap berjalan.
  """
  def progress(cycle, today \\ Attendance.jakarta_today())

  def progress(%Cycle{} = cycle, today) do
    participants =
      Repo.all(
        from p in Participant,
          where: p.cycle_id == ^cycle.id,
          select: %{
            stage: p.stage,
            goals_status: p.goals_status,
            self_submitted_at: p.self_submitted_at,
            self_skipped: p.self_skipped_without_account,
            supervisor_submitted_at: p.supervisor_submitted_at
          }
      )

    total = length(participants)

    counts = %{
      total: total,
      goals_approved:
        Enum.count(participants, &(&1.goals_status in ["disetujui", "tanpa_goals"])),
      self_done: Enum.count(participants, &(&1.self_submitted_at != nil or &1.self_skipped)),
      supervisor_done: Enum.count(participants, &(&1.supervisor_submitted_at != nil)),
      published: Enum.count(participants, &(&1.stage == "diterbitkan")),
      not_rated: Enum.count(participants, &(&1.stage == "tidak_dinilai")),
      overdue: overdue_count(cycle, today)
    }

    Map.put(counts, :percent, fn key ->
      if total == 0, do: 0, else: round(Map.fetch!(counts, key) * 100 / total)
    end)
  end

  def progress(cycle_id, today) when is_integer(cycle_id) do
    cycle_id |> Repo.get!(Cycle) |> progress(today)
  end

  defp overdue_count(cycle, today) do
    if cycle.status in ["berjalan", "kalibrasi"] do
      participants =
        Repo.all(
          from p in Participant,
            where:
              p.cycle_id == ^cycle.id and
                p.stage not in ["diterbitkan", "tidak_dinilai"],
            select: p.stage
        )

      Enum.count(participants, fn stage ->
        deadline = stage_deadline(cycle, stage)
        deadline != nil and Date.compare(today, deadline) == :gt
      end)
    else
      0
    end
  end

  @doc "Batas waktu tahap peserta pada siklusnya."
  def stage_deadline(cycle, "goals"), do: cycle.goals_deadline
  def stage_deadline(cycle, "penilaian_diri"), do: cycle.self_deadline
  def stage_deadline(cycle, "penilaian_atasan"), do: cycle.supervisor_deadline

  def stage_deadline(cycle, stage) when stage in ["tinjauan_hr", "kalibrasi"],
    do: cycle.calibration_deadline

  def stage_deadline(_cycle, _stage), do: nil

  @doc """
  Panel dashboard HR: siklus berjalan/kalibrasi terakhir + progres
  hitungan. Tanpa nilai; pemanggil wajib gate `appraisal.view`.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    cycle =
      Repo.one(
        from c in Cycle,
          where: c.status in ["berjalan", "kalibrasi"],
          order_by: [desc: c.year, desc: c.id],
          limit: 1
      )

    if cycle, do: %{cycle: cycle, progress: progress(cycle, today)}
  end

  @doc "Distribusi kategori x departemen snapshot (terbit) + tidak dinilai."
  def distribution(cycle_id) do
    rows =
      Repo.all(
        from p in Participant,
          where: p.cycle_id == ^cycle_id and p.stage in ["diterbitkan", "tidak_dinilai"],
          group_by: [p.department_name_snapshot, p.stage, p.category],
          select: {p.department_name_snapshot, p.stage, p.category, count(p.id)}
      )

    Enum.map(rows, fn {department, stage, category, count} ->
      %{
        department: department || "Tanpa departemen",
        category: if(stage == "tidak_dinilai", do: "Tidak dinilai", else: category),
        count: count
      }
    end)
    |> Enum.sort_by(&{&1.department, category_order(&1.category)})
  end

  defp category_order("Teladan"), do: 0
  defp category_order("Di atas harapan"), do: 1
  defp category_order("Sesuai harapan"), do: 2
  defp category_order("Di bawah harapan"), do: 3
  defp category_order("Perlu perbaikan besar"), do: 4
  defp category_order("Tidak dinilai"), do: 5
  defp category_order(_other), do: 6

  @doc "Baris laporan hasil per peserta (tanpa komentar/alasan/tanggapan)."
  def report_rows(cycle_id, filters \\ %{}) do
    Participant
    |> where([p], p.cycle_id == ^cycle_id)
    |> filter_participant_department(filters["department_id"] || filters[:department_id])
    |> filter_participant_status(filters["status"] || filters[:status])
    |> filter_participant_category(filters["category"] || filters[:category])
    |> join(:inner, [p], e in assoc(p, :employee))
    |> order_by([p, e], asc: e.name)
    |> preload([:cycle, :employee, :rater_employee])
    |> Repo.all()
  end

  ## Goals

  defp goals_editable?(cycle, participant) do
    participant.stage == "goals" and
      (cycle.status == "berjalan" or
         (cycle.status in ["kalibrasi", "diterbitkan"] and participant.late_filling_open))
  end

  defp goals_actor?(actor, participant) do
    access = access(actor, participant)
    access.self or access.rater or access.hr_manage
  end

  @doc """
  Simpan draf goals (karyawan/penilai/HR untuk peserta tanpa
  akun). Draf hanya terlihat penulisnya; penulis lain tidak bisa
  menimpa draf yang belum diajukan. Baris dengan `id` diperbarui
  di tempat supaya nilai goal yang tidak berubah selamat saat
  goals dibuka kembali HR.
  """
  def save_goals(actor, %Participant{} = participant, goals_attrs) do
    cycle = Repo.get!(Cycle, participant.cycle_id)

    cond do
      not goals_actor?(actor, participant) ->
        {:error, :unauthorized}

      not goals_editable?(cycle, participant) ->
        {:error, :goals_locked}

      participant.goals_status not in ["belum", "draf", "dikembalikan"] ->
        {:error, :goals_locked}

      participant.goals_status == "draf" and
          participant.goals_author_user_id not in [nil, actor.id] ->
        {:error, :goals_draft_by_other}

      true ->
        case normalize_goals(goals_attrs) do
          {:ok, goals} ->
            Notifications.transact(fn ->
              upsert_goals!(participant, goals, actor)
              invalidate_changed_goal_scores!(participant)
              # Invalidasi bisa membuka pengiriman diri/atasan;
              # muat ulang supaya struct tidak basi.
              participant = Repo.get!(Participant, participant.id)

              {:ok, participant} =
                participant
                |> Ecto.Changeset.change(%{
                  goals_status: "draf",
                  goals_awaiting: nil,
                  goals_author_user_id: actor.id,
                  last_stage_by_id: actor.id,
                  last_stage_at: Attendance.utc_now()
                })
                |> Repo.update()

              {:ok, preload_participant(participant)}
            end)

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp normalize_goals(goals) when is_map(goals) do
    goals
    |> Enum.sort_by(fn {key, _} -> parse_integer(key) || 0 end)
    |> Enum.map(fn {_key, value} -> value end)
    |> normalize_goals()
  end

  defp normalize_goals(goals) when is_list(goals) do
    normalized =
      goals
      |> Enum.map(fn goal ->
        %{
          "id" => parse_integer(goal["id"] || goal[:id]),
          "title" => trim(goal["title"] || goal[:title]),
          "target" => trim(goal["target"] || goal[:target]),
          "weight" => parse_integer(goal["weight"] || goal[:weight]) || 0
        }
      end)
      |> Enum.reject(&(&1["title"] in [nil, ""]))

    cond do
      normalized == [] ->
        {:error, :goals_required}

      length(normalized) > 5 ->
        {:error, :goals_too_many}

      Enum.any?(normalized, &(&1["weight"] < 0 or &1["weight"] > 100)) ->
        {:error, :goal_weight_invalid}

      true ->
        {:ok, normalized}
    end
  end

  defp normalize_goals(_goals), do: {:error, :goals_required}

  defp upsert_goals!(participant, goals, actor) do
    existing = Repo.all(from g in Goal, where: g.participant_id == ^participant.id)
    existing_by_id = Map.new(existing, &{&1.id, &1})
    kept_ids = goals |> Enum.map(& &1["id"]) |> Enum.reject(&is_nil/1)

    existing
    |> Enum.reject(&(&1.id in kept_ids))
    |> Enum.each(&Repo.delete!/1)

    goals
    |> Enum.with_index()
    |> Enum.each(fn {goal_attrs, index} ->
      attrs = Map.put(goal_attrs, "position", index)

      case goal_attrs["id"] && existing_by_id[goal_attrs["id"]] do
        %Goal{} = goal ->
          {:ok, _} = goal |> Goal.changeset(attrs) |> Repo.update()

        _ ->
          {:ok, _} =
            %Goal{participant_id: participant.id, created_by_id: actor.id}
            |> Goal.changeset(attrs)
            |> Repo.insert()
      end
    end)
  end

  # Sesudah goals dibuka kembali HR, nilai goal yang judul/target/
  # bobotnya berubah (atau goal dihapus) dihapus; pengiriman diri/
  # atasan yang kehilangan nilai goal dibuka lagi.
  defp invalidate_changed_goal_scores!(participant) do
    snapshot = participant.goals_reopen_snapshot

    if is_map(snapshot) and map_size(snapshot) > 0 do
      current = Repo.all(from g in Goal, where: g.participant_id == ^participant.id)
      current_by_id = Map.new(current, &{to_string(&1.id), &1})

      changed_ids =
        Enum.filter(Map.keys(snapshot), fn goal_id ->
          case current_by_id[goal_id] do
            nil ->
              true

            goal ->
              before = snapshot[goal_id]

              before["title"] != goal.title or before["target"] != goal.target or
                before["weight"] != goal.weight
          end
        end)
        |> Enum.map(&parse_integer/1)

      if changed_ids != [] do
        deleted_self =
          Repo.delete_all(
            from s in Score,
              where:
                s.participant_id == ^participant.id and s.kind == "goal" and
                  s.rater_kind == "diri" and s.goal_id in ^changed_ids
          )
          |> elem(0)

        deleted_supervisor =
          Repo.delete_all(
            from s in Score,
              where:
                s.participant_id == ^participant.id and s.kind == "goal" and
                  s.rater_kind == "atasan" and s.goal_id in ^changed_ids
          )
          |> elem(0)

        changes = %{}

        changes =
          if deleted_self > 0,
            do: Map.put(changes, :self_submitted_at, nil),
            else: changes

        changes =
          if deleted_supervisor > 0 do
            Map.merge(changes, %{
              supervisor_submitted_at: nil,
              supervisor_submitted_by_id: nil,
              supervisor_filled_by_hr: false,
              aspect_score: nil,
              goals_score: nil,
              computed_score: nil,
              official_score: nil,
              category: nil,
              calibrated: false
            })
          else
            changes
          end

        if changes != %{} do
          {:ok, _} = participant |> Ecto.Changeset.change(changes) |> Repo.update()
        end
      end
    end

    :ok
  end

  defp validate_goals_complete(participant) do
    goals = Repo.all(from g in Goal, where: g.participant_id == ^participant.id)

    cond do
      length(goals) < 3 -> {:error, :goals_too_few}
      length(goals) > 5 -> {:error, :goals_too_many}
      Enum.any?(goals, &(trim(&1.target) in [nil, ""])) -> {:error, :goal_target_required}
      Enum.sum(Enum.map(goals, & &1.weight)) != 100 -> {:error, :goals_weight_must_100}
      true -> {:ok, goals}
    end
  end

  @doc """
  Ajukan goals untuk persetujuan: goals karyawan menunggu penilai
  (atau HR bila tanpa atasan), goals penilai/HR menunggu pengakuan
  karyawan. Wajib 3-5 goals, target terisi, bobot berjumlah 100.
  """
  def submit_goals(actor, %Participant{} = participant) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    access = access(actor, participant)

    cond do
      participant.goals_author_user_id != actor.id ->
        {:error, :unauthorized}

      not goals_editable?(cycle, participant) ->
        {:error, :goals_locked}

      participant.goals_status not in ["draf", "dikembalikan"] ->
        {:error, :goals_locked}

      true ->
        case validate_goals_complete(participant) do
          {:error, reason} ->
            {:error, reason}

          {:ok, _goals} ->
            awaiting = if access.self, do: "atasan", else: "karyawan"

            Notifications.transact(fn ->
              {:ok, participant} =
                participant
                |> Ecto.Changeset.change(%{
                  goals_status: "diajukan",
                  goals_awaiting: awaiting,
                  goals_return_reason: nil,
                  last_stage_by_id: actor.id,
                  last_stage_at: Attendance.utc_now()
                })
                |> Repo.update()

              history = history!(participant, "goals_diajukan", actor)

              attrs = %{
                event_type: "appraisal_goals_submitted",
                category: "appraisal",
                title: "Goals appraisal diajukan",
                entity_type: "appraisal_participant",
                entity_id: participant.id,
                dedupe_key: "appraisal_goals_submitted:#{participant.id}:#{history.id}"
              }

              employee = Repo.get!(Employee, participant.employee_id)

              if awaiting == "atasan" do
                body =
                  "Goals appraisal #{employee.name} siklus #{cycle.name} menunggu persetujuan Anda."

                if participant.without_supervisor do
                  notify_hr_manage(
                    participant,
                    Map.merge(attrs, %{body: body, path: hr_path(participant)}),
                    actor
                  )
                else
                  notify_rater(
                    participant,
                    Map.merge(attrs, %{body: body, path: rater_path(participant)}),
                    actor
                  )
                end
              else
                notify_employee(
                  participant,
                  Map.merge(attrs, %{
                    body:
                      "Goals appraisal Anda siklus #{cycle.name} diajukan penilai/HR. Buka Appraisal Saya untuk memahami atau mengembalikannya.",
                    path: self_path(participant)
                  }),
                  actor
                )
              end

              {:ok, preload_participant(participant)}
            end)
        end
    end
  end

  @doc """
  Putuskan goals yang diajukan: penilai/HR menyetujui atau
  mengembalikan beralasan; karyawan mengakui ("Saya pahami") atau
  mengembalikan beralasan.
  """
  def decide_goals(actor, %Participant{} = participant, decision, reason \\ nil) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    access = access(actor, participant)
    reason = trim(reason)

    approver? =
      case participant.goals_awaiting do
        "atasan" -> access.rater or (participant.without_supervisor and access.hr_manage)
        "karyawan" -> access.self
        _ -> false
      end

    cond do
      participant.goals_status != "diajukan" ->
        {:error, :goals_not_submitted}

      not approver? ->
        {:error, :unauthorized}

      decision not in ["setujui", "kembalikan"] ->
        {:error, :invalid_decision}

      decision == "kembalikan" and reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          if decision == "setujui" do
            approve_goals!(actor, cycle, participant, "goals_disetujui", nil)
          else
            {:ok, participant} =
              participant
              |> Ecto.Changeset.change(%{
                goals_status: "dikembalikan",
                goals_awaiting: nil,
                goals_return_reason: reason,
                goals_decided_by_id: actor.id,
                goals_decided_at: Attendance.utc_now(),
                last_stage_by_id: actor.id,
                last_stage_at: Attendance.utc_now()
              })
              |> Repo.update()

            history = history!(participant, "goals_dikembalikan", actor, reason: reason)
            notify_goals_decided(cycle, participant, actor, history, false)
            {:ok, preload_participant(participant)}
          end
        end)
    end
  end

  @doc """
  Tetapkan goals sepihak beralasan bila pihak lain diam (penilai
  atau HR). Goals harus lengkap 3-5 berbobot 100.
  """
  def set_goals_unilateral(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    access = access(actor, participant)
    reason = trim(reason)

    cond do
      not (access.rater or access.hr_manage) ->
        {:error, :unauthorized}

      participant.goals_status not in ["diajukan", "dikembalikan"] ->
        {:error, :goals_not_submitted}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        case validate_goals_complete(participant) do
          {:error, reason_atom} ->
            {:error, reason_atom}

          {:ok, _goals} ->
            Notifications.transact(fn ->
              approve_goals!(actor, cycle, participant, "goals_ditetapkan", reason)
            end)
        end
    end
  end

  defp approve_goals!(actor, cycle, participant, action, reason) do
    next_stage = stage_after_goals(participant)

    {:ok, participant} =
      participant
      |> Ecto.Changeset.change(%{
        goals_status: "disetujui",
        goals_awaiting: nil,
        goals_return_reason: nil,
        goals_reopen_snapshot: nil,
        goals_decided_by_id: actor.id,
        goals_decided_at: Attendance.utc_now(),
        stage: next_stage,
        last_stage_by_id: actor.id,
        last_stage_at: Attendance.utc_now()
      })
      |> Repo.update()

    history =
      history!(participant, action, actor, to_stage: next_stage, reason: reason)

    notify_goals_decided(cycle, participant, actor, history, true)
    {:ok, preload_participant(participant)}
  end

  defp stage_after_goals(participant) do
    cond do
      participant.self_submitted_at == nil and not participant.self_skipped_without_account ->
        "penilaian_diri"

      participant.supervisor_submitted_at == nil ->
        "penilaian_atasan"

      true ->
        "tinjauan_hr"
    end
  end

  defp notify_goals_decided(cycle, participant, actor, history, approved?) do
    employee = Repo.get!(Employee, participant.employee_id)

    attrs = %{
      event_type: "appraisal_goals_decided",
      category: "appraisal",
      title: if(approved?, do: "Goals appraisal disetujui", else: "Goals appraisal dikembalikan"),
      entity_type: "appraisal_participant",
      entity_id: participant.id,
      dedupe_key: "appraisal_goals_decided:#{participant.id}:#{history.id}"
    }

    notify_employee(
      participant,
      Map.merge(attrs, %{
        body:
          "Goals appraisal Anda siklus #{cycle.name} #{if approved?, do: "disetujui dan terkunci", else: "dikembalikan untuk diperbaiki"}. Lihat Appraisal Saya.",
        path: self_path(participant)
      }),
      actor
    )

    notify_rater(
      participant,
      Map.merge(attrs, %{
        body:
          "Goals appraisal #{employee.name} siklus #{cycle.name} #{if approved?, do: "disetujui", else: "dikembalikan"}.",
        path: rater_path(participant)
      }),
      actor
    )
  end

  @doc "Lewati goals beralasan (mis. ditambahkan manual terlambat): nilai akhir dari aspek saja berpenanda."
  def skip_goals(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage != "goals" or participant.goals_status == "disetujui" ->
        {:error, :goals_locked}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          next_stage = stage_after_goals(participant)

          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              goals_status: "tanpa_goals",
              goals_awaiting: nil,
              without_goals: true,
              stage: next_stage,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "goals_dilewati", actor, to_stage: next_stage, reason: reason)

          notify_goals_decided(cycle, participant, actor, history, true)
          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc """
  Buka kembali goals terkunci beralasan (HR): goals kembali draf,
  persetujuan ulang wajib, nilai goal yang berubah dihapus.
  """
  def reopen_goals(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.goals_status not in ["disetujui", "tanpa_goals"] ->
        {:error, :goals_not_approved}

      participant.stage in ["diterbitkan", "tidak_dinilai"] ->
        {:error, :invalid_stage}

      cycle.status not in ["berjalan", "kalibrasi"] ->
        {:error, :cycle_locked}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          goals = Repo.all(from g in Goal, where: g.participant_id == ^participant.id)

          snapshot =
            Map.new(goals, fn goal ->
              {to_string(goal.id),
               %{"title" => goal.title, "target" => goal.target, "weight" => goal.weight}}
            end)

          author_id =
            Notifications.active_user_id_for_employee(participant.employee_id) || actor.id

          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              goals_status: if(goals == [], do: "belum", else: "draf"),
              goals_awaiting: nil,
              goals_author_user_id: author_id,
              goals_reopen_snapshot: snapshot,
              without_goals: false,
              stage: "goals",
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "goals_dibuka_kembali", actor,
              to_stage: "goals",
              reason: reason
            )

          attrs = %{
            event_type: "appraisal_goals_reopened",
            category: "appraisal",
            title: "Goals appraisal dibuka kembali",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_goals_reopened:#{participant.id}:#{history.id}"
          }

          notify_employee(
            participant,
            Map.merge(attrs, %{
              body:
                "Goals appraisal Anda siklus #{cycle.name} dibuka kembali oleh HR dan perlu diajukan ulang. Lihat Appraisal Saya.",
              path: self_path(participant)
            }),
            actor
          )

          notify_rater(
            participant,
            Map.merge(attrs, %{
              body: "Goals appraisal bawahan Anda siklus #{cycle.name} dibuka kembali oleh HR.",
              path: rater_path(participant)
            }),
            actor
          )

          {:ok, preload_participant(participant)}
        end)
    end
  end

  ## Penilaian diri & atasan

  defp filling_allowed?(cycle, participant) do
    cycle.status == "berjalan" or
      (cycle.status in ["kalibrasi", "diterbitkan"] and participant.late_filling_open)
  end

  @doc "Simpan draf penilaian diri (hanya karyawan sendiri yang melihat sebelum terkirim)."
  def save_self_scores(actor, participant, attrs),
    do: save_scores(actor, participant, attrs, "diri", false)

  @doc "Kirim penilaian diri: mengunci isian, terlihat penilai + HR, nilai diri tidak masuk nilai akhir."
  def submit_self_scores(actor, participant, attrs),
    do: save_scores(actor, participant, attrs, "diri", true)

  @doc "Simpan draf penilaian atasan (penilai, atau HR berpenanda tanpa atasan)."
  def save_supervisor_scores(actor, participant, attrs),
    do: save_scores(actor, participant, attrs, "atasan", false)

  @doc "Kirim penilaian atasan: nilai akhir terhitung berbobot, masuk tinjauan HR."
  def submit_supervisor_scores(actor, participant, attrs),
    do: save_scores(actor, participant, attrs, "atasan", true)

  defp save_scores(actor, %Participant{} = participant, attrs, rater_kind, submit?) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    access = access(actor, participant)

    {stage, authorized?} =
      case rater_kind do
        "diri" ->
          {"penilaian_diri", access.self}

        "atasan" ->
          hr_filling =
            access.hr_manage and
              (participant.without_supervisor or cycle.status in ["kalibrasi", "diterbitkan"])

          {"penilaian_atasan", access.rater or hr_filling}
      end

    cond do
      not authorized? ->
        {:error, :unauthorized}

      participant.stage != stage ->
        {:error, :invalid_stage}

      not filling_allowed?(cycle, participant) and
          not (rater_kind == "atasan" and access.hr_manage and
                   cycle.status in ["kalibrasi", "diterbitkan"]) ->
        {:error, :filling_locked}

      true ->
        Notifications.transact(fn ->
          upsert_scores!(participant, cycle, attrs, rater_kind)

          comment = trim(attrs["comment"] || attrs[:comment])

          participant =
            case rater_kind do
              "diri" ->
                {:ok, participant} =
                  participant
                  |> Ecto.Changeset.change(%{self_comment: comment})
                  |> Repo.update()

                participant

              "atasan" ->
                {:ok, participant} =
                  participant
                  |> Ecto.Changeset.change(%{supervisor_comment: comment})
                  |> Repo.update()

                participant
            end

          if submit? do
            submit_scores!(actor, cycle, participant, rater_kind, access)
          else
            {:ok, preload_participant(participant)}
          end
        end)
    end
  end

  defp upsert_scores!(participant, cycle, attrs, rater_kind) do
    aspect_ids =
      MapSet.new(Repo.all(from a in CycleAspect, where: a.cycle_id == ^cycle.id, select: a.id))

    goal_ids =
      MapSet.new(
        Repo.all(from g in Goal, where: g.participant_id == ^participant.id, select: g.id)
      )

    for {id, value} <- score_params(attrs["aspects"] || attrs[:aspects]),
        MapSet.member?(aspect_ids, id),
        value in 1..5 do
      upsert_score!(participant, "aspek", id, nil, rater_kind, value)
    end

    for {id, value} <- score_params(attrs["goals"] || attrs[:goals]),
        MapSet.member?(goal_ids, id),
        value in 1..5 do
      upsert_score!(participant, "goal", nil, id, rater_kind, value)
    end

    :ok
  end

  defp score_params(params) when is_map(params) do
    Enum.map(params, fn {id, value} -> {parse_integer(id), parse_integer(value)} end)
  end

  defp score_params(_params), do: []

  defp upsert_score!(participant, kind, aspect_id, goal_id, rater_kind, value) do
    existing =
      case kind do
        "aspek" ->
          Repo.one(
            from s in Score,
              where:
                s.participant_id == ^participant.id and s.kind == "aspek" and
                  s.rater_kind == ^rater_kind and s.cycle_aspect_id == ^aspect_id
          )

        "goal" ->
          Repo.one(
            from s in Score,
              where:
                s.participant_id == ^participant.id and s.kind == "goal" and
                  s.rater_kind == ^rater_kind and s.goal_id == ^goal_id
          )
      end

    case existing do
      nil ->
        {:ok, _} =
          %Score{participant_id: participant.id}
          |> Score.changeset(%{
            kind: kind,
            cycle_aspect_id: aspect_id,
            goal_id: goal_id,
            rater_kind: rater_kind,
            value: value
          })
          |> Repo.insert()

      score ->
        {:ok, _} = score |> Score.changeset(%{value: value}) |> Repo.update()
    end
  end

  defp scores_complete?(participant, cycle, rater_kind) do
    aspect_count =
      Repo.aggregate(from(a in CycleAspect, where: a.cycle_id == ^cycle.id), :count)

    goal_count =
      if participant.goals_status == "disetujui" do
        Repo.aggregate(from(g in Goal, where: g.participant_id == ^participant.id), :count)
      else
        0
      end

    scored_aspects =
      Repo.aggregate(
        from(s in Score,
          where:
            s.participant_id == ^participant.id and s.kind == "aspek" and
              s.rater_kind == ^rater_kind
        ),
        :count
      )

    scored_goals =
      Repo.aggregate(
        from(s in Score,
          where:
            s.participant_id == ^participant.id and s.kind == "goal" and
              s.rater_kind == ^rater_kind
        ),
        :count
      )

    scored_aspects >= aspect_count and scored_goals >= goal_count
  end

  defp submit_scores!(actor, cycle, participant, "diri", _access) do
    if scores_complete?(participant, cycle, "diri") do
      {:ok, participant} =
        participant
        |> Ecto.Changeset.change(%{
          self_submitted_at: Attendance.utc_now(),
          stage: "penilaian_atasan",
          last_stage_by_id: actor.id,
          last_stage_at: Attendance.utc_now()
        })
        |> Repo.update()

      history = history!(participant, "diri_dikirim", actor, to_stage: "penilaian_atasan")
      employee = Repo.get!(Employee, participant.employee_id)

      attrs = %{
        event_type: "appraisal_self_submitted",
        category: "appraisal",
        title: "Penilaian diri appraisal terkirim",
        entity_type: "appraisal_participant",
        entity_id: participant.id,
        dedupe_key: "appraisal_self_submitted:#{participant.id}:#{history.id}"
      }

      if participant.without_supervisor do
        notify_hr_manage(
          participant,
          Map.merge(attrs, %{
            body:
              "Penilaian diri #{employee.name} siklus #{cycle.name} terkirim; tahap atasan diisi HR (tanpa atasan).",
            path: hr_path(participant)
          }),
          actor
        )
      else
        notify_rater(
          participant,
          Map.merge(attrs, %{
            body:
              "Penilaian diri #{employee.name} siklus #{cycle.name} terkirim. Isi penilaian atasan di Appraisal Bawahan.",
            path: rater_path(participant)
          }),
          actor
        )
      end

      {:ok, preload_participant(participant)}
    else
      {:error, :scores_incomplete}
    end
  end

  defp submit_scores!(actor, cycle, participant, "atasan", access) do
    if scores_complete?(participant, cycle, "atasan") do
      {aspect_score, goals_score, computed} = compute_scores(participant, cycle)

      {:ok, participant} =
        participant
        |> Ecto.Changeset.change(%{
          supervisor_submitted_at: Attendance.utc_now(),
          supervisor_submitted_by_id: actor.id,
          supervisor_filled_by_hr: not access.rater,
          aspect_score: aspect_score,
          goals_score: goals_score,
          computed_score: computed,
          official_score: nil,
          category: nil,
          calibrated: false,
          without_goals: participant.goals_status != "disetujui",
          late_filling_open: false,
          stage: "tinjauan_hr",
          last_stage_by_id: actor.id,
          last_stage_at: Attendance.utc_now()
        })
        |> Repo.update()

      history = history!(participant, "atasan_dikirim", actor, to_stage: "tinjauan_hr")
      employee = Repo.get!(Employee, participant.employee_id)

      Events.notify_permission_holders(
        "appraisal.view",
        %{
          event_type: "appraisal_supervisor_submitted",
          category: "appraisal",
          title: "Penilaian atasan appraisal terkirim",
          body:
            "Penilaian atasan untuk #{employee.name} siklus #{cycle.name} terkirim dan menunggu tinjauan HR.",
          path: hr_path(participant),
          entity_type: "appraisal_participant",
          entity_id: participant.id,
          dedupe_key: "appraisal_supervisor_submitted:#{participant.id}:#{history.id}"
        },
        exclude_user_ids: [actor.id]
      )

      {:ok, preload_participant(participant)}
    else
      {:error, :scores_incomplete}
    end
  end

  @doc """
  Hitung nilai aspek/goals/akhir terhitung dari nilai atasan
  berbobot, bulat 2 desimal half-up. Tanpa goals disetujui nilai
  akhir dari aspek saja. Nilai diri tidak ikut.
  """
  def compute_scores(participant, cycle) do
    aspects = Repo.all(from a in CycleAspect, where: a.cycle_id == ^cycle.id)
    goals = Repo.all(from g in Goal, where: g.participant_id == ^participant.id)

    scores =
      Repo.all(
        from s in Score,
          where: s.participant_id == ^participant.id and s.rater_kind == "atasan"
      )

    aspect_values =
      Map.new(Enum.filter(scores, &(&1.kind == "aspek")), &{&1.cycle_aspect_id, &1.value})

    goal_values = Map.new(Enum.filter(scores, &(&1.kind == "goal")), &{&1.goal_id, &1.value})

    aspect_score =
      weighted_average(Enum.map(aspects, &{aspect_values[&1.id], &1.weight}))

    goals_score =
      if participant.goals_status == "disetujui" and goals != [] do
        weighted_average(Enum.map(goals, &{goal_values[&1.id], &1.weight}))
      end

    computed =
      if goals_score do
        Decimal.new(cycle.aspects_weight)
        |> Decimal.mult(aspect_score)
        |> Decimal.add(Decimal.mult(Decimal.new(cycle.goals_weight), goals_score))
        |> Decimal.div(Decimal.new(100))
        |> Decimal.round(2, :half_up)
      else
        aspect_score
      end

    {aspect_score, goals_score, computed}
  end

  defp weighted_average(pairs) do
    total =
      Enum.reduce(pairs, Decimal.new(0), fn
        {nil, _weight}, acc -> acc
        {value, weight}, acc -> Decimal.add(acc, Decimal.new(value * weight))
      end)

    total |> Decimal.div(Decimal.new(100)) |> Decimal.round(2, :half_up)
  end

  ## Tinjauan, kalibrasi, rekomendasi, terbit

  @doc "Kembalikan peserta ke tahap atasan beralasan (HR tidak mengedit nilai atasan langsung)."
  def return_to_supervisor(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage not in ["tinjauan_hr", "kalibrasi"] ->
        {:error, :invalid_stage}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              stage: "penilaian_atasan",
              supervisor_submitted_at: nil,
              supervisor_submitted_by_id: nil,
              supervisor_filled_by_hr: false,
              aspect_score: nil,
              goals_score: nil,
              computed_score: nil,
              official_score: nil,
              category: nil,
              calibrated: false,
              late_filling_open: cycle.status in ["kalibrasi", "diterbitkan"],
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "dikembalikan_hr", actor,
              to_stage: "penilaian_atasan",
              reason: reason
            )

          employee = Repo.get!(Employee, participant.employee_id)

          attrs = %{
            event_type: "appraisal_returned_to_supervisor",
            category: "appraisal",
            title: "Penilaian appraisal dikembalikan HR",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_returned:#{participant.id}:#{history.id}"
          }

          if participant.without_supervisor do
            notify_hr_manage(
              participant,
              Map.merge(attrs, %{
                body:
                  "Penilaian atasan #{employee.name} siklus #{cycle.name} dikembalikan untuk dilengkapi (diisi HR, tanpa atasan).",
                path: hr_path(participant)
              }),
              actor
            )
          else
            notify_rater(
              participant,
              Map.merge(attrs, %{
                body:
                  "Penilaian atasan untuk #{employee.name} siklus #{cycle.name} dikembalikan HR untuk dilengkapi. Lihat Appraisal Bawahan.",
                path: rater_path(participant)
              }),
              actor
            )
          end

          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc """
  Selesaikan tinjauan HR tanpa kalibrasi: nilai resmi = nilai
  terhitung, masuk tahap kalibrasi siap terbit. Rekomendasi
  tindak lanjut opsional ikut disimpan.
  """
  def complete_review(actor, %Participant{} = participant, attrs \\ %{}) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage != "tinjauan_hr" ->
        {:error, :invalid_stage}

      true ->
        case recommendation_changes(attrs) do
          {:error, reason} ->
            {:error, reason}

          {:ok, recommendation} ->
            official = participant.official_score || participant.computed_score

            {:ok, participant} =
              participant
              |> Ecto.Changeset.change(
                Map.merge(recommendation, %{
                  stage: "kalibrasi",
                  official_score: official,
                  category: category_for_score(official),
                  last_stage_by_id: actor.id,
                  last_stage_at: Attendance.utc_now()
                })
              )
              |> Repo.update()

            history!(participant, "tinjauan_selesai", actor, to_stage: "kalibrasi")
            {:ok, preload_participant(participant)}
        end
    end
  end

  @doc """
  Kalibrasi nilai akhir resmi 1,00-5,00 berkategori alasan +
  catatan wajib. Nilai asli atasan dan terhitung tetap tersimpan;
  alasan terlihat karyawan sesudah terbit.
  """
  def calibrate(actor, %Participant{} = participant, attrs) do
    official = parse_decimal(attrs["official_score"] || attrs[:official_score])
    category = attrs["reason_category"] || attrs[:reason_category]
    note = trim(attrs["note"] || attrs[:note])

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage not in ["tinjauan_hr", "kalibrasi"] ->
        {:error, :invalid_stage}

      official == nil or Decimal.compare(official, Decimal.new(1)) == :lt or
          Decimal.compare(official, Decimal.new(5)) == :gt ->
        {:error, :official_score_invalid}

      category not in Calibration.reason_categories() ->
        {:error, :reason_category_required}

      note in [nil, ""] ->
        {:error, :reason_required}

      true ->
        official = Decimal.round(official, 2, :half_up)
        previous = participant.official_score || participant.computed_score

        Repo.transaction(fn ->
          {:ok, _calibration} =
            %Calibration{participant_id: participant.id, actor_id: actor.id}
            |> Calibration.changeset(%{
              previous_score: previous,
              new_score: official,
              reason_category: category,
              note: note
            })
            |> Repo.insert()

          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              stage: "kalibrasi",
              official_score: official,
              category: category_for_score(official),
              calibrated: true,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history!(participant, "kalibrasi", actor,
            to_stage: "kalibrasi",
            reason_category: category,
            reason: note
          )

          preload_participant(participant)
        end)
    end
  end

  @doc "Rekomendasi tindak lanjut (OI-35): dicatat HR/penilai, tidak memicu apa pun otomatis."
  def set_recommendation(actor, %Participant{} = participant, attrs) do
    access = access(actor, participant)

    cond do
      not (access.hr_manage or access.rater) ->
        {:error, :unauthorized}

      participant.stage not in ["tinjauan_hr", "kalibrasi"] ->
        {:error, :invalid_stage}

      true ->
        case recommendation_changes(attrs) do
          {:error, reason} ->
            {:error, reason}

          {:ok, changes} ->
            {:ok, participant} =
              participant |> Ecto.Changeset.change(changes) |> Repo.update()

            {:ok, preload_participant(participant)}
        end
    end
  end

  defp recommendation_changes(attrs) do
    category = empty_to_nil(attrs["recommendation_category"] || attrs[:recommendation_category])
    text = trim(attrs["recommendation_text"] || attrs[:recommendation_text])

    if category == nil or category in @recommendation_categories do
      {:ok, %{recommendation_category: category, recommendation_text: text}}
    else
      {:error, :recommendation_category_invalid}
    end
  end

  @doc "Terbitkan hasil satu peserta (sudah kalibrasi, nilai resmi ada)."
  def publish_participant(actor, %Participant{} = participant) do
    cycle = Repo.get!(Cycle, participant.cycle_id)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage != "kalibrasi" or participant.official_score == nil ->
        {:error, :not_ready_to_publish}

      cycle.status not in ["berjalan", "kalibrasi", "diterbitkan"] ->
        {:error, :cycle_locked}

      true ->
        Notifications.transact(fn ->
          {:ok, publish_participant!(actor, cycle, participant)}
        end)
    end
  end

  defp publish_participant!(actor, cycle, participant) do
    {:ok, participant} =
      participant
      |> Ecto.Changeset.change(%{
        stage: "diterbitkan",
        category: participant.category || category_for_score(participant.official_score),
        published_at: Attendance.utc_now(),
        published_by_id: actor.id,
        late_filling_open: false,
        last_stage_by_id: actor.id,
        last_stage_at: Attendance.utc_now()
      })
      |> Repo.update()

    history = history!(participant, "diterbitkan", actor, to_stage: "diterbitkan")

    notify_employee(
      participant,
      %{
        event_type: "appraisal_published",
        category: "appraisal",
        title: "Hasil appraisal diterbitkan",
        body:
          "Hasil appraisal Anda siklus #{cycle.name} sudah diterbitkan. Lihat Appraisal Saya untuk hasil lengkap dan tanggapan.",
        path: self_path(participant),
        entity_type: "appraisal_participant",
        entity_id: participant.id,
        dedupe_key: "appraisal_published:#{participant.id}:#{history.id}"
      },
      actor
    )

    preload_participant(participant)
  end

  @doc "Buka kembali hasil terbit beralasan: kembali kalibrasi, terbit ulang wajib."
  def reopen_participant(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage != "diterbitkan" ->
        {:error, :invalid_stage}

      cycle.status == "ditutup" ->
        {:error, :cycle_locked}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          previous_official = participant.official_score

          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              stage: "kalibrasi",
              published_at: nil,
              published_by_id: nil,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "dibuka_kembali", actor,
              to_stage: "kalibrasi",
              reason:
                "Nilai resmi sebelumnya #{format_score(previous_official)}. Alasan: #{reason}"
            )

          attrs = %{
            event_type: "appraisal_reopened",
            category: "appraisal",
            title: "Hasil appraisal dibuka kembali",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_reopened:#{participant.id}:#{history.id}"
          }

          notify_employee(
            participant,
            Map.merge(attrs, %{
              body:
                "Hasil appraisal Anda siklus #{cycle.name} dibuka kembali oleh HR untuk diperiksa ulang; hasil final akan diterbitkan ulang.",
              path: self_path(participant)
            }),
            actor
          )

          notify_rater(
            participant,
            Map.merge(attrs, %{
              body: "Hasil appraisal bawahan Anda siklus #{cycle.name} dibuka kembali oleh HR.",
              path: rater_path(participant)
            }),
            actor
          )

          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc "Tanggapan tertulis karyawan atas hasil terbit (bisa diubah sebelum siklus ditutup)."
  def set_response(actor, %Participant{} = participant, text) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    access = access(actor, participant)
    text = trim(text)

    cond do
      not access.self ->
        {:error, :unauthorized}

      participant.stage != "diterbitkan" ->
        {:error, :invalid_stage}

      cycle.status == "ditutup" ->
        {:error, :cycle_locked}

      true ->
        {:ok, participant} =
          participant
          |> Ecto.Changeset.change(%{
            response_text: text,
            response_updated_at: if(text, do: Attendance.utc_now())
          })
          |> Repo.update()

        {:ok, preload_participant(participant)}
    end
  end

  @doc "Tandai tidak dinilai beralasan (keluar di tengah siklus dll); bukan nilai nol, tidak diterbitkan."
  def mark_not_rated(actor, %Participant{} = participant, reason) do
    cycle = Repo.get!(Cycle, participant.cycle_id)
    reason = trim(reason)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      participant.stage in ["diterbitkan", "tidak_dinilai"] ->
        {:error, :invalid_stage}

      cycle.status == "ditutup" ->
        {:error, :cycle_locked}

      reason in [nil, ""] ->
        {:error, :reason_required}

      true ->
        Notifications.transact(fn ->
          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              stage: "tidak_dinilai",
              not_rated_reason: reason,
              late_filling_open: false,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "tidak_dinilai", actor,
              to_stage: "tidak_dinilai",
              reason: reason
            )

          notify_employee(
            participant,
            %{
              event_type: "appraisal_not_rated",
              category: "appraisal",
              title: "Status appraisal siklus ini",
              body:
                "Anda tercatat tidak dinilai pada siklus #{cycle.name}. Hubungi HR bila ada pertanyaan.",
              path: self_path(participant),
              entity_type: "appraisal_participant",
              entity_id: participant.id,
              dedupe_key: "appraisal_not_rated:#{participant.id}:#{history.id}"
            },
            actor
          )

          {:ok, preload_participant(participant)}
        end)
    end
  end

  @doc "Buka pengisian susulan per peserta saat siklus kalibrasi/diterbitkan."
  def open_late_filling(actor, %Participant{} = participant, reason \\ nil) do
    cycle = Repo.get!(Cycle, participant.cycle_id)

    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      cycle.status not in ["kalibrasi", "diterbitkan"] ->
        {:error, :invalid_cycle_transition}

      participant.stage not in ["goals", "penilaian_diri", "penilaian_atasan"] ->
        {:error, :invalid_stage}

      true ->
        Notifications.transact(fn ->
          {:ok, participant} =
            participant
            |> Ecto.Changeset.change(%{
              late_filling_open: true,
              last_stage_by_id: actor.id,
              last_stage_at: Attendance.utc_now()
            })
            |> Repo.update()

          history =
            history!(participant, "pengisian_susulan", actor, reason: trim(reason))

          employee = Repo.get!(Employee, participant.employee_id)

          attrs = %{
            event_type: "appraisal_late_filling",
            category: "appraisal",
            title: "Pengisian susulan appraisal dibuka",
            entity_type: "appraisal_participant",
            entity_id: participant.id,
            dedupe_key: "appraisal_late_filling:#{participant.id}:#{history.id}"
          }

          case participant.stage do
            "penilaian_atasan" ->
              if participant.without_supervisor do
                notify_hr_manage(
                  participant,
                  Map.merge(attrs, %{
                    body:
                      "Pengisian susulan penilaian atasan #{employee.name} siklus #{cycle.name} dibuka (diisi HR, tanpa atasan).",
                    path: hr_path(participant)
                  }),
                  actor
                )
              else
                notify_rater(
                  participant,
                  Map.merge(attrs, %{
                    body:
                      "Pengisian susulan penilaian atasan #{employee.name} siklus #{cycle.name} dibuka HR. Isi di Appraisal Bawahan.",
                    path: rater_path(participant)
                  }),
                  actor
                )
              end

            _stage ->
              notify_employee(
                participant,
                Map.merge(attrs, %{
                  body:
                    "Pengisian susulan appraisal siklus #{cycle.name} dibuka HR untuk Anda. Lengkapi tahap Anda di Appraisal Saya.",
                  path: self_path(participant)
                }),
                actor
              )

              notify_rater(
                participant,
                Map.merge(attrs, %{
                  body:
                    "Pengisian susulan appraisal #{employee.name} siklus #{cycle.name} dibuka HR.",
                  path: rater_path(participant)
                }),
                actor
              )
          end

          {:ok, preload_participant(participant)}
        end)
    end
  end

  ## Pengingat batas tahap (worker Reminders harian)

  @doc """
  Pengingat H-7/H-1/lewat batas tahap ke pihak yang belum mengisi
  (lewat batas juga pemegang appraisal.view), dedupe per peserta +
  tahap + jarak. Dipanggil worker Reminders 08.00 Asia/Jakarta.
  Email tanpa nilai/komentar (isi sama in-app).
  """
  def send_deadline_reminders(today \\ Attendance.jakarta_today()) do
    cycles =
      Repo.all(from c in Cycle, where: c.status in ["berjalan", "kalibrasi"])

    results =
      Enum.flat_map(cycles, fn cycle ->
        participants =
          Repo.all(
            from p in Participant,
              where:
                p.cycle_id == ^cycle.id and
                  p.stage not in ["diterbitkan", "tidak_dinilai"],
              preload: [:employee]
          )

        Enum.map(participants, &deadline_reminder(cycle, &1, today))
      end)

    Notifications.merge_results(results)
  end

  defp deadline_reminder(cycle, participant, today) do
    deadline = stage_deadline(cycle, participant.stage)
    days_left = deadline && Date.diff(deadline, today)

    bucket =
      cond do
        deadline == nil -> nil
        days_left in 2..7 -> "h7"
        days_left in 0..1 -> "h1"
        days_left < 0 -> "lewat"
        true -> nil
      end

    if bucket == nil do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      stage_label = Participant.stage_label(participant.stage)

      when_text =
        cond do
          days_left > 1 -> "berakhir #{days_left} hari lagi (#{format_date(deadline)})"
          days_left == 1 -> "berakhir besok (#{format_date(deadline)})"
          days_left == 0 -> "berakhir hari ini (#{format_date(deadline)})"
          true -> "sudah lewat sejak #{format_date(deadline)}"
        end

      attrs = %{
        event_type: "appraisal_deadline_reminder",
        category: "appraisal",
        title: "Pengingat batas waktu appraisal",
        entity_type: "appraisal_participant",
        entity_id: participant.id,
        dedupe_key: "appraisal_deadline:#{participant.id}:#{participant.stage}:#{bucket}"
      }

      responsible = responsible_parties(cycle, participant)

      results =
        Enum.map(responsible, fn
          {:user, user_id, path} ->
            body =
              "Batas waktu #{String.downcase(stage_label)} #{participant.employee.name} siklus #{cycle.name} #{when_text}. Lengkapi tahap ini di HRIS."

            {:ok, result} =
              Notifications.notify([user_id], Map.merge(attrs, %{body: body, path: path}))

            Map.put(result, :skipped_without_account, 0)

          {:employee, employee_id, path} ->
            body =
              "Batas waktu #{String.downcase(stage_label)} siklus #{cycle.name} #{when_text}. Lengkapi tahap Anda di HRIS."

            notify_employee_id(employee_id, Map.merge(attrs, %{body: body, path: path}), nil)

          {:hr_manage, path} ->
            body =
              "Batas waktu #{String.downcase(stage_label)} #{participant.employee.name} siklus #{cycle.name} #{when_text} (tanpa atasan, ditangani HR)."

            Events.notify_permission_holders(
              "appraisal.manage",
              Map.merge(attrs, %{body: body, path: path})
            )

          {:hr_review, path} ->
            body =
              "Batas waktu #{String.downcase(stage_label)} #{participant.employee.name} siklus #{cycle.name} #{when_text}."

            Events.notify_permission_holders(
              "appraisal.manage",
              Map.merge(attrs, %{body: body, path: path})
            )
        end)

      results =
        if bucket == "lewat" do
          hr_result =
            Events.notify_permission_holders(
              "appraisal.view",
              Map.merge(attrs, %{
                body:
                  "Batas waktu #{String.downcase(stage_label)} #{participant.employee.name} siklus #{cycle.name} #{when_text} dan belum selesai.",
                path: hr_path(participant)
              })
            )

          [hr_result | results]
        else
          results
        end

      Notifications.merge_results(results)
    end
  end

  # Pihak yang harus bertindak pada tahap peserta saat ini.
  defp responsible_parties(_cycle, participant) do
    case participant.stage do
      "goals" ->
        case {participant.goals_status, participant.goals_awaiting} do
          {"diajukan", "atasan"} ->
            if participant.without_supervisor do
              [{:hr_manage, hr_path(participant)}]
            else
              [{:employee, participant.rater_employee_id, rater_path(participant)}]
            end

          {"diajukan", "karyawan"} ->
            if Notifications.active_user_id_for_employee(participant.employee_id) do
              [{:employee, participant.employee_id, self_path(participant)}]
            else
              [{:hr_manage, hr_path(participant)}]
            end

          {"draf", _} ->
            cond do
              participant.goals_author_user_id == nil ->
                [{:employee, participant.employee_id, self_path(participant)}]

              Notifications.active_user_id_for_employee(participant.employee_id) ==
                  participant.goals_author_user_id ->
                [{:employee, participant.employee_id, self_path(participant)}]

              true ->
                [{:user, participant.goals_author_user_id, rater_path(participant)}]
            end

          _ ->
            if Notifications.active_user_id_for_employee(participant.employee_id) do
              [{:employee, participant.employee_id, self_path(participant)}]
            else
              [{:hr_manage, hr_path(participant)}]
            end
        end

      "penilaian_diri" ->
        [{:employee, participant.employee_id, self_path(participant)}]

      "penilaian_atasan" ->
        if participant.without_supervisor or
             Notifications.active_user_id_for_employee(participant.rater_employee_id) == nil do
          [{:hr_manage, hr_path(participant)}]
        else
          [{:employee, participant.rater_employee_id, rater_path(participant)}]
        end

      stage when stage in ["tinjauan_hr", "kalibrasi"] ->
        [{:hr_review, hr_path(participant)}]

      _ ->
        []
    end
  end

  defp format_date(date), do: Hris.Notifications.Templates.format_date(date)

  ## Helper bersama

  defp history!(participant, action, actor, opts \\ []) do
    {:ok, history} =
      %StageHistory{
        participant_id: participant.id,
        actor_id: actor && actor.id
      }
      |> StageHistory.changeset(%{
        action: action,
        from_stage: Keyword.get(opts, :from_stage),
        to_stage: Keyword.get(opts, :to_stage),
        reason_category: Keyword.get(opts, :reason_category),
        reason: Keyword.get(opts, :reason)
      })
      |> Repo.insert()

    history
  end

  defp self_path(participant), do: "/appraisal-saya?peserta=#{participant.id}"
  defp rater_path(participant), do: "/atasan/appraisal/#{participant.id}"
  defp hr_path(participant), do: "/hr/appraisal/#{participant.cycle_id}/peserta/#{participant.id}"

  defp notify_employee(participant, attrs, actor) do
    notify_employee_id(participant.employee_id, attrs, actor)
  end

  defp notify_rater(participant, attrs, actor) do
    if participant.rater_employee_id do
      notify_employee_id(participant.rater_employee_id, attrs, actor)
    else
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    end
  end

  defp notify_employee_id(employee_id, attrs, actor) do
    {:ok, result} =
      Notifications.notify_employee(employee_id, attrs, exclude_user_ids: [actor && actor.id])

    result
  end

  defp notify_hr_manage(participant, attrs, actor) do
    Events.notify_permission_holders("appraisal.manage", attrs,
      exclude_user_ids: [actor && actor.id]
    )
    |> tap(fn _ -> participant end)
  end

  defp trim(nil), do: nil

  defp trim(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim(value), do: value

  defp empty_to_nil(value) when value in [nil, ""], do: nil
  defp empty_to_nil(value), do: value

  defp parse_boolean(value, _default) when value in [true, "true", "1"], do: true
  defp parse_boolean(value, _default) when value in [false, "false", "0"], do: false
  defp parse_boolean(_value, default), do: default

  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp parse_decimal(%Decimal{} = value), do: value
  defp parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp parse_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp parse_decimal(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.replace(",", ".")

    case Decimal.parse(normalized) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp parse_decimal(_value), do: nil
end
