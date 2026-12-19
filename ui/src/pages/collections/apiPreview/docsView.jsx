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

export default function DocsView({ collection }) {
  const baseURL = getApiExampleURL()
  const isSuperusersOnly = collection.viewRule === null
  const name = collection.name

  const responses = [
    {
      title: 200,
      value: JSON.stringify(getDummyRecord(collection), null, 2),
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

        const record = await pb.collection('${name}').getOne('RECORD_ID', {
          expand: 'relField1,relField2.subRelField',
        });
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

        final record = await pb.collection('${name}').getOne('RECORD_ID',
          expand: 'relField1,relField2.subRelField',
        );
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl \\
          -H 'Authorization:TOKEN' \\
          '${baseURL}/api/collections/${name}/records/RECORD_ID'
      `,
    },
  ]

  const pathRows = [
    {
      name: 'id',
      type: 'String',
      description: 'ID of the record to view.',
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
      <p>Fetch a single {name} record.</p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="GET"
        path={
          <>
            /api/collections/{name}/records/<strong>:id</strong>
          </>
        }
        extra={isSuperusersOnly ? 'Requires superuser Authorization:TOKEN header' : null}
      />
      <ParamTable label="Path params" rows={pathRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
