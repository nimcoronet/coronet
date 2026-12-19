import {
  ApiAlert,
  CodeTabs,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL } from './docsUtils.js'

export default function DocsDelete({ collection }) {
  const baseURL = getApiExampleURL()
  const isSuperusersOnly = collection.deleteRule === null
  const name = collection.name

  const responses = [
    {
      title: 204,
      value: 'null',
    },
    {
      title: 400,
      value: errorJson(
        400,
        'Failed to delete record. Make sure that the record is not part of a required relation reference.',
      ),
    },
  ]
  if (isSuperusersOnly) {
    responses.push({
      title: 403,
      value: errorJson(403, 'Only superusers can access this action.'),
    })
  }
  responses.push({
    title: 404,
    value: errorJson(404, "The requested resource wasn't found."),
  })

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        await pb.collection('${name}').delete('RECORD_ID');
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

        await pb.collection('${name}').delete('RECORD_ID');
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl -X DELETE \\
          -H 'Authorization:TOKEN' \\
          '${baseURL}/api/collections/${name}/records/RECORD_ID'
      `,
    },
  ]

  const pathRows = [
    {
      name: 'id',
      type: 'String',
      description: 'ID of the record to delete.',
    },
  ]

  return (
    <div>
      <p>Delete a single {name} record.</p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="DELETE"
        path={
          <>
            /api/collections/{name}/records/<strong>:id</strong>
          </>
        }
        extra={isSuperusersOnly ? 'Requires superuser Authorization:TOKEN header' : null}
      />
      <ParamTable label="Path params" rows={pathRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
