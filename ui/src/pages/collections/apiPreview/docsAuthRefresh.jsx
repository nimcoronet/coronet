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
import { errorJson, getApiExampleURL, getDummyRecord } from './docsUtils.js'

export default function DocsAuthRefresh({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name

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
      title: 401,
      value: errorJson(
        401,
        'The request requires valid record authorization token to be set.',
      ),
    },
    {
      title: 403,
      value: errorJson(
        403,
        'The authorized record model is not allowed to perform this action.',
      ),
    },
    {
      title: 404,
      value: errorJson(404, 'Missing auth record context.'),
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

        const authData = await pb.collection('${name}').authRefresh();

        // after the above you can also access the refreshed auth data from the authStore
        console.log(pb.authStore.isValid);
        console.log(pb.authStore.token);
        console.log(pb.authStore.record.id);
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

        final authData = await pb.collection('${name}').authRefresh();

        // after the above you can also access the refreshed auth data from the authStore
        print(pb.authStore.isValid);
        print(pb.authStore.token);
        print(pb.authStore.record.id);
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl -X POST \\
          -H 'Authorization:TOKEN' \\
          '${baseURL}/api/collections/${name}/auth-refresh'
      `,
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
      <p>Returns a new auth response (token and record data) for an already authenticated record.</p>
      <p>
        This method is usually called by users on page/screen reload to ensure that the previously
        stored data in <code>pb.authStore</code> is still valid and up-to-date.
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="POST"
        path={`/api/collections/${name}/auth-refresh`}
        extra={
          <>
            Requires
            <br />
            Authorization:TOKEN header
          </>
        }
      />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
