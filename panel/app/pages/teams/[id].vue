<script setup lang="ts">
const { t } = useI18n()
const route = useRoute()
const { call } = useAdmin()
const { date, bytes, count } = useFormat()
const errorText = useErrorText()

interface MemberRow {
  account_id: string
  email: string | null
  owner: boolean
  roles: { vault_id: string, role: 'reader' | 'editor' | 'manager' }[]
  joined_at: string | null
  left_at: string | null
  cut_off_at: string | null
}
interface TeamDetail {
  name: string
  created_at: string
  managed: boolean
  teams_on: boolean
  member_list: MemberRow[]
  vault_list: { id: string, records: number, storage_bytes: number }[]
}

const id = computed(() => String(route.params.id))
const { data: team, error, status, refresh } = useAsyncData(
  () => `admin-team-${id.value}`,
  () => call<TeamDetail>(`/teams/${id.value}`),
  { server: false },
)
useHead({ title: () => team.value?.name ?? t('nav.teams') })

const records = computed(() => team.value?.vault_list.reduce((sum, vault) => sum + vault.records, 0) ?? 0)
const storage = computed(() => team.value?.vault_list.reduce((sum, vault) => sum + vault.storage_bytes, 0) ?? 0)

const pending = ref<MemberRow | null>(null)
const busy = ref(false)
const actionError = ref('')

const dialog = computed(() => {
  const member = pending.value
  if (!member) return null
  const email = member.email
  return member.cut_off_at
    ? { title: t('team.takeBackTitle', { email }), body: t('team.takeBackBody'), label: t('team.takeBack'), danger: false }
    : { title: t('team.cutOffTitle', { email }), body: t('team.cutOffBody'), label: t('team.cutOff'), danger: true }
})

async function run() {
  const member = pending.value
  if (!member) return
  busy.value = true
  actionError.value = ''
  try {
    await call(`/teams/${id.value}/members/${member.account_id}/${member.cut_off_at ? 'take-back' : 'cut-off'}`, { method: 'POST' })
  }
  catch (e) {
    actionError.value = errorText(e)
  }
  finally {
    pending.value = null
    await refresh()
    busy.value = false
  }
}
</script>

<template>
  <div class="mx-auto flex max-w-5xl flex-col gap-6 px-4 py-8 lg:px-6 lg:py-10">
    <NuxtLink
      to="/teams"
      class="text-sm font-medium text-muted hover:text-brand"
    >
      <span
        class="inline-block rtl:rotate-180"
        aria-hidden="true"
      >&larr;</span> {{ t('team.back') }}
    </NuxtLink>

    <AppLoading v-if="status === 'pending' && !team" />
    <AppError
      v-else-if="error || !team"
      :message="errorText(error)"
      @retry="refresh"
    />

    <template v-else>
      <header class="min-w-0">
        <h1 class="break-words text-2xl font-extrabold tracking-tight lg:text-3xl">
          <bdi>{{ team.name }}</bdi>
        </h1>
        <div class="mt-2 flex flex-wrap items-center gap-2 text-sm text-muted">
          <TeamStatus :team="team" />
          <span>{{ t('users.created', { date: date(team.created_at) }) }}</span>
        </div>
      </header>

      <TeamsOff v-if="!team.teams_on" />

      <p
        v-if="actionError"
        class="text-sm text-danger"
        role="alert"
      >
        {{ actionError }}
      </p>

      <section
        class="grid gap-4 sm:grid-cols-4"
        :aria-label="t('team.summary')"
      >
        <div
          v-for="item in [
            { label: t('teams.members'), value: count(team.member_list.length) },
            { label: t('teams.vaults'), value: count(team.vault_list.length) },
            { label: t('users.records'), value: count(records) },
            { label: t('users.storage'), value: bytes(storage) },
          ]"
          :key="item.label"
          class="card flex flex-col gap-1 p-4"
        >
          <span class="text-xs font-medium uppercase tracking-wide text-muted">{{ item.label }}</span>
          <span class="text-lg tabular-nums font-bold">{{ item.value }}</span>
        </div>
      </section>

      <section class="flex flex-col gap-3">
        <h2 class="text-xl font-bold">
          {{ t('teams.members') }}
        </h2>
        <ul class="card divide-y divide-line">
          <li
            v-for="member in team.member_list"
            :key="member.account_id"
            class="flex flex-wrap items-center gap-3 px-4 py-3"
          >
            <div class="min-w-0 flex-1 basis-60">
              <NuxtLink
                v-if="member.email"
                :to="`/users/${member.account_id}`"
                class="break-all font-semibold text-ink hover:text-brand"
                dir="ltr"
              >{{ member.email }}</NuxtLink>
              <span
                v-else
                class="font-semibold text-muted"
              >{{ t('team.deletedAccount') }}</span>
              <MembershipDates :member="member" />
              <ul
                v-if="member.roles.length"
                class="mt-1 flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted"
              >
                <li
                  v-for="role in member.roles"
                  :key="role.vault_id"
                >
                  <span class="num">{{ role.vault_id.slice(0, 8) }}</span>: {{ t(`team.roles.${role.role}`) }}
                </li>
              </ul>
            </div>
            <div class="flex flex-wrap items-center gap-3">
              <MembershipBadges :member="member" />
              <button
                v-if="member.email && !member.left_at"
                type="button"
                class="btn btn-quiet px-3 py-1.5"
                @click="pending = member"
              >
                {{ member.cut_off_at ? t('team.takeBack') : t('team.cutOff') }}
              </button>
            </div>
          </li>
        </ul>
      </section>

      <section class="flex flex-col gap-3">
        <h2 class="text-xl font-bold">
          {{ t('teams.vaults') }}
        </h2>
        <p
          v-if="!team.vault_list.length"
          class="card p-6 text-center text-muted"
        >
          {{ t('team.noVaults') }}
        </p>
        <template v-else>
          <p class="text-sm text-muted">
            {{ t('team.vaultsNote') }}
          </p>
          <ul class="card divide-y divide-line">
            <li
              v-for="vault in team.vault_list"
              :key="vault.id"
              class="flex flex-wrap items-center gap-3 px-4 py-3"
            >
              <div class="min-w-0 flex-1 basis-60 break-all text-sm">
                <span class="num"><b>{{ vault.id.slice(0, 8) }}</b>{{ vault.id.slice(8) }}</span>
              </div>
              <span class="text-xs text-muted">
                {{ t('users.itemCount', vault.records) }}
                · <span class="tabular-nums">{{ bytes(vault.storage_bytes) }}</span>
              </span>
            </li>
          </ul>
        </template>
      </section>
    </template>

    <ConfirmDialog
      :open="!!dialog"
      :title="dialog?.title ?? ''"
      :body="dialog?.body ?? ''"
      :confirm-label="dialog?.label ?? ''"
      :danger="dialog?.danger"
      :busy="busy"
      @confirm="run"
      @cancel="pending = null"
    />
  </div>
</template>
