<script setup lang="ts">
// Every server setting, where its value comes from, and a way to change it.
// A value set in the environment wins and locks the field here. Secret
// values never come back from the server: the field only says one is set.
const { t } = useI18n()
const { session, call } = useAdmin()
const errorText = useErrorText()
useHead({ title: () => t('nav.settings') })

interface SettingRow {
  key: string
  secret: boolean
  kind: 'text' | 'choice'
  choices: string[] | null
  locked: boolean
  origin: 'env' | 'database' | 'default'
  configured: boolean
  value?: string | null
}

const GROUPS: { id: string, keys: string[] }[] = [
  { id: 'general', keys: ['public_url', 'time_zone', 'registration_mode', 'relay_agents', 'teams', 'backups', 'update_check'] },
  { id: 'email', keys: ['smtp_host', 'smtp_port', 'smtp_security', 'smtp_username', 'smtp_password', 'smtp_from'] },
  { id: 'accounts', keys: ['require_totp', 'require_totp_grace_days', 'account_deletion_days'] },
  { id: 'security', keys: ['device_idle_days', 'signin_limit_per_account', 'signin_limit_per_address', 'signin_alert_failures', 'signin_alert_codes'] },
]
const LTR = new Set(['public_url', 'smtp_host', 'smtp_port', 'smtp_username', 'smtp_password', 'smtp_from', 'device_idle_days', 'signin_limit_per_account', 'signin_limit_per_address', 'signin_alert_failures', 'signin_alert_codes', 'require_totp_grace_days', 'account_deletion_days'])

const { data: rows, error, status, refresh } = useAsyncData('admin-settings', () => call<SettingRow[]>('/settings'), { server: false })
const REMOVED = null
const drafts = reactive<Record<string, string | typeof REMOVED>>({})
const saving = ref(false)
const saved = ref(false)
const fieldError = ref<{ key: string, text: string } | null>(null)
const formError = ref('')

function reset() {
  for (const row of rows.value ?? []) drafts[row.key] = row.secret ? '' : (row.value ?? '')
  fieldError.value = null
  formError.value = ''
}
watch(rows, reset, { immediate: true })

const byKey = computed(() => Object.fromEntries((rows.value ?? []).map(r => [r.key, r])))

watch(rows, () => {
  const zone = byKey.value.time_zone?.value
  if (session.value && zone) session.value.time_zone = zone
})

function changed(row: SettingRow): boolean {
  return row.secret ? drafts[row.key] !== '' : drafts[row.key] !== (row.value ?? '')
}
function removable(row: SettingRow): boolean {
  return row.secret && !row.locked && row.origin === 'database'
}
function removing(row: SettingRow): boolean {
  return drafts[row.key] === REMOVED
}
function toggleRemoval(row: SettingRow) {
  drafts[row.key] = removing(row) ? '' : REMOVED
}
const changes = computed(() => (rows.value ?? []).filter(r => !r.locked && changed(r)))

async function save() {
  if (!changes.value.length) return
  saving.value = true
  saved.value = false
  fieldError.value = null
  formError.value = ''
  try {
    await call('/settings', { method: 'PUT', body: { values: Object.fromEntries(changes.value.map(r => [r.key, drafts[r.key] ?? ''])) } })
    await refresh()
    saved.value = true
  }
  catch (e) {
    const key = e instanceof AdminApiError ? e.key : null
    if (key && byKey.value[key]) fieldError.value = { key, text: errorText(e) }
    else formError.value = errorText(e)
  }
  finally {
    saving.value = false
  }
}
watch(changes, (list) => {
  if (list.length) saved.value = false
})

function origin(row: SettingRow): string {
  if (row.locked) return t('settings.origin.env')
  if (row.origin === 'database') return t('settings.origin.database')
  return row.configured ? t('settings.origin.default') : t('settings.origin.unset')
}

function secretHint(row: SettingRow): string {
  if (!row.secret || !row.configured || row.locked) return ''
  return removing(row) ? t('settings.secretRemoving') : t('settings.secretSet')
}
function showsHint(row: SettingRow): boolean {
  return !drafts[row.key] && secretHint(row) !== ''
}
</script>

<template>
  <div class="mx-auto flex max-w-4xl flex-col gap-8 px-4 py-8 lg:px-6 lg:py-10">
    <header>
      <h1 class="text-3xl font-extrabold tracking-tight">
        {{ t('settings.title') }}
      </h1>
      <p class="mt-2 max-w-2xl text-muted">
        {{ t('settings.intro') }}
      </p>
    </header>

    <AppLoading v-if="status === 'pending' && !rows" />
    <AppError
      v-else-if="error"
      @retry="refresh"
    />

    <form
      v-else
      class="flex flex-col gap-8 pb-4"
      @submit.prevent="save"
    >
      <section
        v-for="group in GROUPS"
        :key="group.id"
        class="flex flex-col gap-3"
      >
        <h2 class="text-xl font-bold">
          {{ t(`settings.groups.${group.id}`) }}
        </h2>
        <div class="card divide-y divide-line">
          <template
            v-for="key in group.keys"
            :key="key"
          >
            <div
              v-if="byKey[key]"
              class="flex flex-col gap-3 p-4 sm:flex-row sm:items-start sm:gap-6"
            >
              <div class="sm:w-2/5">
                <label
                  :id="`setting-${key}-label`"
                  :for="`setting-${key}`"
                  class="font-semibold"
                >{{ t(`settings.keys.${key}.label`) }}</label>
                <p class="mt-1 text-xs leading-relaxed text-muted">
                  {{ t(`settings.keys.${key}.help`) }}
                </p>
              </div>
              <div class="flex flex-1 flex-col gap-2">
                <select
                  v-if="byKey[key]!.kind === 'choice'"
                  :id="`setting-${key}`"
                  v-model="drafts[key]"
                  class="field"
                  :disabled="byKey[key]!.locked"
                >
                  <option
                    v-for="choice in byKey[key]!.choices ?? []"
                    :key="choice"
                    :value="choice"
                  >
                    {{ key === 'time_zone' ? choice : t(`settings.choices.${key}.${choice}`) }}
                  </option>
                </select>
                <input
                  v-else
                  :id="`setting-${key}`"
                  v-model="drafts[key]"
                  class="field"
                  :type="byKey[key]!.secret ? 'password' : 'text'"
                  :dir="LTR.has(key) && !showsHint(byKey[key]!) ? 'ltr' : undefined"
                  :disabled="byKey[key]!.locked || removing(byKey[key]!)"
                  :placeholder="secretHint(byKey[key]!)"
                  autocomplete="off"
                  spellcheck="false"
                >
                <div class="flex flex-wrap items-center gap-2">
                  <span
                    class="badge"
                    :class="byKey[key]!.locked ? 'bg-warning/10 text-warning' : 'bg-tint text-muted'"
                  >{{ origin(byKey[key]!) }}</span>
                  <span
                    v-if="removing(byKey[key]!)"
                    class="badge bg-danger/10 text-danger"
                  >{{ t('settings.willRemove') }}</span>
                  <span
                    v-else-if="!byKey[key]!.locked && changed(byKey[key]!)"
                    class="badge bg-brand/10 text-brand"
                  >{{ t('settings.changed') }}</span>
                  <button
                    v-if="removable(byKey[key]!)"
                    type="button"
                    class="btn btn-quiet ms-auto px-3 py-1.5"
                    :aria-describedby="`setting-${key}-label`"
                    :disabled="saving"
                    @click="toggleRemoval(byKey[key]!)"
                  >
                    {{ removing(byKey[key]!) ? t('settings.keepSecret') : t('settings.removeSecret') }}
                  </button>
                </div>
                <p
                  v-if="byKey[key]!.locked"
                  class="text-xs text-muted"
                >
                  {{ t('settings.lockedHelp') }}
                </p>
                <p
                  v-if="fieldError?.key === key"
                  class="text-xs text-danger"
                  role="alert"
                >
                  {{ fieldError.text }}
                </p>
              </div>
            </div>
          </template>
        </div>
      </section>

      <!-- Appears only with unsaved changes; saves the whole page at once. -->
      <div
        v-if="changes.length || saved || formError"
        class="sticky bottom-0 -mx-4 flex flex-wrap items-center gap-3 border-t border-line bg-page/95 px-4 py-3 backdrop-blur lg:-mx-6 lg:px-6"
        role="status"
      >
        <span
          class="text-sm"
          :class="formError ? 'text-danger' : saved && !changes.length ? 'text-success' : 'text-ink'"
        >{{ formError || (changes.length ? t('settings.unsaved', changes.length) : t('settings.saved')) }}</span>
        <template v-if="changes.length">
          <button
            type="button"
            class="btn btn-quiet ms-auto"
            :disabled="saving"
            @click="reset"
          >
            {{ t('settings.discard') }}
          </button>
          <button
            type="submit"
            class="btn btn-primary"
            :disabled="saving"
          >
            {{ saving ? t('common.working') : t('settings.save') }}
          </button>
        </template>
      </div>
    </form>
  </div>
</template>
