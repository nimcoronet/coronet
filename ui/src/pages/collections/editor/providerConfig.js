export const LARK_SITES = {
  lark: {
    label: 'Lark (International)',
    authURL: 'https://accounts.larksuite.com/open-apis/authen/v1/authorize',
    tokenURL: 'https://open.larksuite.com/open-apis/authen/v2/oauth/token',
    userInfoURL: 'https://open.larksuite.com/open-apis/authen/v1/user_info',
  },
  feishu: {
    label: 'Feishu (China)',
    authURL: 'https://accounts.feishu.cn/open-apis/authen/v1/authorize',
    tokenURL: 'https://open.feishu.cn/open-apis/authen/v2/oauth/token',
    userInfoURL: 'https://open.feishu.cn/open-apis/authen/v1/user_info',
  },
}

export function isOidcProvider(name) {
  return name === 'oidc' || /^oidc\d+$/.test(String(name || ''))
}

export function applyLarkSite(config, site) {
  const urls = LARK_SITES[site] || LARK_SITES.lark
  return {
    ...config,
    authURL: urls.authURL,
    tokenURL: urls.tokenURL,
    userInfoURL: urls.userInfoURL,
  }
}

export function larkSiteFromConfig(config) {
  const authURL = String(config?.authURL || '')
  return authURL.includes('feishu.cn') ? 'feishu' : 'lark'
}

export function createDefaultProviderConfig(providerInfo) {
  const name = providerInfo?.name || ''
  const base = {
    name,
    clientId: '',
    clientSecret: '',
    displayName: '',
    authURL: '',
    tokenURL: '',
    userInfoURL: '',
    pkce: null,
    extra: {},
  }
  if (isOidcProvider(name)) {
    base.displayName = providerInfo?.displayName || 'OIDC'
    base.pkce = true
    base.authURL = ''
    base.tokenURL = ''
    base.extra = {}
    return base
  }
  if (name === 'microsoft') {
    base.authURL = 'https://login.microsoftonline.com/common/oauth2/v2.0/authorize'
    base.tokenURL = 'https://login.microsoftonline.com/common/oauth2/v2.0/token'
    base.extra = { idTokenEmailClaim: '' }
    return base
  }
  if (name === 'lark') {
    return applyLarkSite(base, 'lark')
  }
  return base
}
