export const name = 'fix-core_oauth_providers';

export async function run(pb, ctx) {
  const providerCollection = (name, provider) =>
    ctx.capture(() =>
      pb.collections.create({
        name,
        type: 'auth',
        oauth2: {
          enabled: true,
          providers: [
            {
              name: provider,
              clientId: 'cid',
              clientSecret: 'csecret',
            },
          ],
        },
      }),
    );

  const results = {
    instagram: await providerCollection('fixcore_o2_instagram', 'instagram'),
    okta: await providerCollection('fixcore_o2_okta', 'okta'),
    instagram2: await providerCollection('fixcore_o2_instagram2', 'instagram2'),
  };

  // `instagram2` must be usable by the provider defaults as well. Strip the
  // random OAuth state/code verifier values before returning them.
  const methods = await pb.collection('fixcore_o2_instagram2').listAuthMethods();
  const authProviders = (methods.authProviders || []).map((p) => ({
    name: p.name,
    displayName: p.displayName,
    codeChallengeMethod: p.codeChallengeMethod,
    hasCodeVerifier: typeof p.codeVerifier === 'string' && p.codeVerifier.length > 0,
  }));
  return { ...results, authProviders };
}
