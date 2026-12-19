import { useEffect, useState } from 'react'
import { useToast } from '../../../components/Toasts.jsx'
import { handleApiError, pb } from '../../../pb.js'
import {
  ApiAlert,
  CodeTabs,
  FieldsInfo,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL } from './docsUtils.js'

export default function DocsListAuthMethods({ collection }) {
  const baseURL = getApiExampleURL()
  const toast = useToast()
  const name = collection.name
  const [loading, setLoading] = useState(true)
  const [authMethods, setAuthMethods] = useState([])

  useEffect(() => {
    let alive = true
    pb.collection(name)
      .listAuthMethods({ requestKey: null })
      .then((result) => {
        if (!alive) return
        setAuthMethods(result)
        setLoading(false)
      })
      .catch((err) => {
        if (!alive) return
        handleApiError(err, toast, null, 'Failed to load auth methods.')
        setLoading(false)
      })
    return () => {
      alive = false
    }
  }, [name, toast])

  const responses = [
    {
      title: 200,
      value: loading ? '...' : JSON.stringify(authMethods, null, 2),
    },
    {
      title: 404,
      value: errorJson(404, 'Missing collection context.'),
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

        const result = await pb.collection('${name}').listAuthMethods();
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

        final result = await pb.collection('${name}').listAuthMethods();
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl '${baseURL}/api/collections/${name}/auth-methods'
      `,
    },
  ]

  const queryRows = [
    {
      name: 'fields',
      type: 'String',
      description: <FieldsInfo />,
    },
  ]

  return (
    <div>
      <p>Returns a public list with all allowed {name} authentication methods.</p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="GET" path={`/api/collections/${name}/auth-methods`} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
