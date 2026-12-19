import {
  ApiAlert,
  CodeTabs,
  ExpandInfo,
  FieldsInfo,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL, getDummyRecord, sentenize } from './docsUtils.js'

export default function DocsAuthWithPassword({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name
  const identityFields = collection.passwordAuth?.identityFields || []
  const exampleIdentityLabel =
    identityFields.length === 0 ? 'NONE' : 'YOUR_' + identityFields.join('_OR_').toUpperCase()

  const responses = [
    {
      title: 200,
      value: JSON.stringify(
        {
          token: '...JWT...',
          record: getDummyRecord(collection),
        },
        null,
        2,
      ),
    },
    {
      title: 400,
      value: errorJson(400, 'Failed to authenticate.', {
        identity: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
  ]

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        const authData = await pb.collection('${name}').authWithPassword(
          '${exampleIdentityLabel}',
          'YOUR_PASSWORD',
        );

        // after the above you can also access the auth data from the authStore
        console.log(pb.authStore.isValid);
        console.log(pb.authStore.token);
        console.log(pb.authStore.record.id);

        // "logout"
        pb.authStore.clear();
      `,
      footnote: <SdkDocsLink sdk="js" />,
    },
    {
      title: 'Dart SDK',
      language: 'dart',
      value: `
        import 'package:pocketbase/pocketbase.dart';

        final pb = PocketBase('${baseURL}');

        ...

        final authData = await pb.collection('${name}').authWithPassword(
          '${exampleIdentityLabel}',
          'YOUR_PASSWORD',
        );

        // after the above you can also access the auth data from the authStore
        print(pb.authStore.isValid);
        print(pb.authStore.token);
        print(pb.authStore.record.id);

        // "logout"
        pb.authStore.clear();
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "identity":"${exampleIdentityLabel}", "password":"YOUR_PASSWORD" }' \\
          '${baseURL}/api/collections/${name}/auth-with-password'
      `,
    },
  ]

  const bodyRows = [
    {
      name: (
        <>
          <span className="font-monospace">identity</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: `${sentenize(identityFields.join(' or '), false)} of the record to authenticate.`,
    },
    {
      name: (
        <>
          <span className="font-monospace">identityField</span>{' '}
          <em className="text-body-secondary fw-normal">(optional)</em>
        </>
      ),
      type: 'String',
      description: (
        <>
          In case of multiple identity fields, explicitly set the field name to use when searching
          for the auth record.
          <br />
          Leave it empty for auto detection.
        </>
      ),
    },
    {
      name: (
        <>
          <span className="font-monospace">password</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The auth record password.',
    },
  ]

  const queryRows = [
    {
      name: 'expand',
      type: 'String',
      description: <ExpandInfo />,
    },
    {
      name: 'fields',
      type: 'String',
      description: <FieldsInfo />,
    },
  ]

  return (
    <div>
      <p>
        Authenticate with combination of <strong>{identityFields.join('/')}</strong> and{' '}
        <strong>password</strong>.
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/auth-with-password`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
