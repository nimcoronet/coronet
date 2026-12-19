import CodeBlock from '../../../components/CodeBlock.jsx'
import {
  ApiAlert,
  CodeTabs,
  ExpandInfo,
  FieldsInfo,
  FilterSyntax,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL, getDummyRecord } from './docsUtils.js'

export default function DocsList({ collection }) {
  const baseURL = getApiExampleURL()
  const isSuperusersOnly = collection.listRule === null
  const isView = collection.type === 'view'
  const name = collection.name

  const responses = [
    {
      title: 200,
      value: JSON.stringify(
        {
          page: 1,
          perPage: 30,
          totalPages: 1,
          totalItems: 2,
          items: [getDummyRecord(collection), getDummyRecord(collection)],
        },
        null,
        2,
      ),
    },
    {
      title: 400,
      value: errorJson(400, 'Something went wrong while processing your request.'),
    },
  ]
  if (isSuperusersOnly) {
    responses.push({
      title: 403,
      value: errorJson(403, 'Only superusers can access this action.'),
    })
  }

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        // fetch a paginated records list
        const resultList = await pb.collection('${name}').getList(1, 50, {
          filter: 'someField1 != someField2',
        });

        // you can also fetch all records at once via getFullList
        const records = await pb.collection('${name}').getFullList({
          sort: '-someField',
        });

        // or fetch only the first record that matches the specified filter
        const record = await pb.collection('${name}').getFirstListItem(
          'someField="test"',
          { expand: 'relField1,relField2.subRelField' },
        );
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

        // fetch a paginated records list
        final resultList = await pb.collection('${name}').getList(
          page: 1,
          perPage: 50,
          filter: 'someField1 != someField2',
        );

        // you can also fetch all records at once via getFullList
        final records = await pb.collection('${name}').getFullList(
          sort: '-someField',
        );

        // or fetch only the first record that matches the specified filter
        final record = await pb.collection('${name}').getFirstListItem(
          'someField="test"',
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
          '${baseURL}/api/collections/${name}/records?perPage=50'
      `,
    },
  ]

  const queryRows = [
    {
      name: 'page',
      type: 'Number',
      description: 'The page (aka. offset) of the paginated list (default to 1).',
    },
    {
      name: 'perPage',
      type: 'Number',
      description: 'Specify the max returned records per page (default to 30).',
    },
    {
      name: 'sort',
      type: 'String',
      description: (
        <>
          <p className="mb-2">
            Specify the records order attribute(s).
            <br />
            Add -/+ (default) in front of the attribute for DESC / ASC order.
          </p>
          <p className="mb-2">For example:</p>
          <CodeBlock code={'// DESC by created and ASC by id\n?sort=-created,id'} />
          <p className="mb-0">
            In addition to the collection non-hidden fields, the following special sort fields
            could be also used: <code>@random</code>
            {!isView && (
              <>
                {' '}
                <code>@rowid</code>
              </>
            )}
            .
          </p>
        </>
      ),
    },
    {
      name: 'filter',
      type: 'String',
      description: (
        <>
          <p className="mb-2">Filter the returned records. For example:</p>
          <CodeBlock code="?filter=(id='abc' && created>'2022-01-01')" />
          <div className="small text-body-secondary mt-1 mb-2">
            All query params must be properly URL encoded (the SDKs do this automatically).
          </div>
          <FilterSyntax />
        </>
      ),
    },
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
    {
      name: 'skipTotal',
      type: 'Boolean',
      description: (
        <>
          <p className="mb-2">
            If set to <code>1/true</code> the total counts query will be skipped and the response
            fields <code>totalItems</code> and <code>totalPages</code> will have -1 value.
          </p>
          <p className="mb-0">
            This could drastically speed up the search queries when the total counters are not
            needed or cursor based pagination is used. For optimization purposes, it is set by
            default in the <code>getFirstListItem()</code> and <code>getFullList()</code> SDKs
            methods.
          </p>
        </>
      ),
    },
  ]

  return (
    <div>
      <p>Fetch a paginated {name} records list, supporting sorting and filtering.</p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="GET"
        path={`/api/collections/${name}/records`}
        extra={isSuperusersOnly ? 'Requires superuser Authorization:TOKEN header' : null}
      />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
