import CodeBlock from '../../../components/CodeBlock.jsx'
import { ApiAlert, CodeTabs, ResponseTabs, SdkDocsLink, SectionTitle } from './components.jsx'
import { dedent, errorJson, getApiExampleURL, getDummyRecord } from './docsUtils.js'

export default function DocsBatch({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name

  const response400 = {
    status: 400,
    message: 'Batch transaction failed.',
    data: {
      requests: {
        1: {
          code: 'batch_request_failed',
          message: 'Batch request failed.',
          response: {
            status: 400,
            message: 'Failed to create record.',
            data: {
              id: {
                code: 'validation_min_text_constraint',
                message: 'Must be at least 3 character(s).',
                params: { min: 3 },
              },
            },
          },
        },
      },
    },
  }

  const responses = [
    {
      title: 200,
      value: JSON.stringify(
        [
          { status: 200, body: getDummyRecord(collection) },
          { status: 200, body: getDummyRecord(collection) },
        ],
        null,
        2,
      ),
    },
    { title: 400, value: JSON.stringify(response400, null, 2) },
    { title: 403, value: errorJson(403, 'Batch requests are not allowed.') },
  ]

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        const batch = pb.createBatch();

        batch.collection('${name}').create({ ... });
        batch.collection('${name}').update('RECORD_ID', { ... });
        batch.collection('${name}').delete('RECORD_ID');
        batch.collection('${name}').upsert({ ... });

        const result = await batch.send();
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

        final batch = pb.createBatch();

        batch.collection('${name}').create(body: { ... });
        batch.collection('${name}').update('RECORD_ID', body: { ... });
        batch.collection('${name}').delete('RECORD_ID');
        batch.collection('${name}').upsert(body: { ... });

        final result = await batch.send();
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl -X POST \\
          -H 'Authorization:TOKEN' \\
          -H 'Content-Type:application/json' \\
          -d '{ "requests": [...] }' \\
          '${baseURL}/api/batch'
      `,
    },
  ]

  const formDataSnippet = dedent(`
    const batchBody = new FormData();

    batchBody.append("@jsonPayload", JSON.stringify({
      requests: [
        // create
        {
          url: "/api/collections/users/records?expand=someRelField",
          method: "POST",
          body: { someField: "test1" }
        },
        // update
        {
          url: "/api/collections/users/records/RECORD_ID",
          method: "PATCH",
          body: { someField: "test2" }
        }
      ]
    }))

    // bind file to the first request
    batchBody.append("requests.0.someFileField", new File(...))

    // bind file to the second request
    batchBody.append("requests.1.someFileField", new File(...))
  `)

  return (
    <div>
      <p>
        Batch and transactional create/update/upsert/delete of multiple records in a single
        request.
      </p>
      <div className="alert alert-warning">
        <p className="fw-bold mb-2">
          The batch Web API need to be explicitly enabled and configured from the{' '}
          <a href="#/settings" target="_blank" rel="noopener noreferrer" title="Open in new tab">
            App settings
          </a>
          .
        </p>
        <p className="mb-0">
          Because this endpoint process the requests in a single DB transaction it could degrade
          the performance of your application if not used with proper care and configuration (use
          smaller max processing and body size limits, avoid large file uploads over slow S3
          networks and custom hooks that communicate with slow external APIs).
        </p>
      </div>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path="/api/batch" />
      <p>
        The request accepts only 1 required <code>requests: Array&lt;Request&gt;</code> parameter
        that defines the list of the batch requests to process.
      </p>
      <p>
        When using the official SDKs the batch requests are transparently constructed by their
        service handler.
      </p>
      <p>For the cases when you don&apos;t use the SDKs, the she supported batch request actions are:</p>
      <ul>
        <li>
          record create - <code>POST /api/collections/&#123;collection&#125;/records</code>
        </li>
        <li>
          record update - <code>PATCH /api/collections/&#123;collection&#125;/records</code>
        </li>
        <li>
          record upsert - <code>PUT /api/collections/&#123;collection&#125;/records</code>
          <br />
          <small className="text-body-secondary">(the body must have an &quot;id&quot; field)</small>
        </li>
        <li>
          record delete -{' '}
          <code>DELETE /api/collections/&#123;collection&#125;/records/&#123;id&#125;</code>
        </li>
      </ul>
      <p>
        Each batch <em>Request</em> element has the following properties:
      </p>
      <ul>
        <li>
          <code>url</code> <em> (could include query parameters)</em>
        </li>
        <li>
          <code>method</code> <em> (GET, POST, PUT, PATCH, DELETE)</em>
        </li>
        <li>
          <code>headers</code>
          <br />
          <em>
            (custom per-request Authorization header is not supported at the moment, aka. all batch
            requests have the same auth state)
          </em>
        </li>
        <li>
          <code>body</code>
          <br />
          When the batch request is send as <code>multipart/form-data</code>, the regular batch
          action fields are expected to be submitted as serialized json under the{' '}
          <code>@jsonPayload</code> field and file keys need to follow the pattern{' '}
          <code>requests.N.fileField</code> or <code>requests[N].fileField</code>.
          <br />
          Again this is handled transparently by the official SDKs, but for example if you prefer
          to manually construct a JS <code>FormData</code> body, then it could look something like:
          <CodeBlock code={formDataSnippet} className="mt-2" />
        </li>
      </ul>
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
